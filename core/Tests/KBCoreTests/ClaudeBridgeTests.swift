import Foundation
import Testing
@testable import KBCore

@Suite struct ClaudeBridgeTests {
    static let fullHelp = (ClaudeCapabilities.required + ClaudeCapabilities.optional.map(\.option)
        + ["--model", "--debug", "--tools", "--settings", "--agents", "--bare"]).map { "  \($0) <x>  something" }.joined(separator: "\n")

    func caps(help: String = fullHelp, version: String = "2.1.346 (Claude Code)") -> ClaudeCapabilities {
        ClaudeCapabilities(path: "/x/claude", versionText: version, help: help)
    }

    func launch(_ caps: ClaudeCapabilities?) -> ClaudeLaunch {
        var l = ClaudeLaunch(executable: URL(fileURLWithPath: "/x/claude"), pluginRoot: "/p", systemPrompt: "s", sessionID: "id",
                             workingDirectory: URL(fileURLWithPath: "/tmp"))
        l.partialMessages = true
        l.disallowedTools = ["AskUserQuestion"]
        l.mcpConfig = "{}"
        l.name = "n"
        l.capabilities = caps
        return l
    }

    @Test func aFullHelpOffersEverything() {
        let c = caps()
        #expect(c.missingRequired.isEmpty)
        #expect(c.missingOptional.isEmpty)
        #expect(c.problems.isEmpty)
        #expect(launch(c).arguments == launch(nil).arguments)
    }

    @Test func aHelpItCantReadOffersEverything() {
        let c = caps(help: "Usage: claude")
        #expect(c.options.isEmpty)
        #expect(c.offers("--plugin-dir"))
        #expect(c.problems.isEmpty)
    }

    @Test func optionsItLacksAreLeftOutAndSaid() {
        let help = Self.fullHelp.split(separator: "\n").filter { !$0.contains("--plugin-dir") && !$0.contains("--mcp-config") }.joined(separator: "\n")
        let c = caps(help: help)
        let args = launch(c).arguments
        #expect(!args.contains("--plugin-dir"))
        #expect(!args.contains("--mcp-config"))
        #expect(args.contains("--include-partial-messages"))
        #expect(c.problems.map(\.kind) == ["options.optional"])
        #expect(c.problems[0].text.contains("--plugin-dir, --mcp-config"))
    }

    @Test func requiredOptionsStayAndAreSaid() {
        let help = Self.fullHelp.split(separator: "\n").filter { !$0.contains("--input-format") }.joined(separator: "\n")
        let c = caps(help: help)
        #expect(launch(c).arguments.contains("--input-format"))
        #expect(c.problems.first?.kind == "options.required")
    }

    @Test func oneShotDropsThePluginDirTheCLILacks() {
        let help = Self.fullHelp.split(separator: "\n").filter { !$0.contains("--plugin-dir") }.joined(separator: "\n")
        let args = ClaudeOneShot.arguments(prompt: "p", pluginRoot: "/p", model: "", allowedTools: ["Read"], capabilities: caps(help: help))
        #expect(!args.contains("--plugin-dir"))
        #expect(ClaudeOneShot.arguments(prompt: "p", pluginRoot: "/p", model: "", allowedTools: ["Read"], capabilities: nil).contains("--plugin-dir"))
    }

    @Test func newerThanTested() {
        #expect(caps(version: "9.0.0 (Claude Code)").newerThanTested)
        #expect(!caps(version: "2.1.346 (Claude Code)").newerThanTested)
        #expect(!caps(version: "garbage").newerThanTested)
    }

    @Test func theStreamCheckFindsMissingShapesOnce() {
        var check = ClaudeStreamCheck()
        #expect(check.observe(#"{"type":"system","subtype":"init","session_id":"a","mcp_servers":[],"slash_commands":[]}"#).isEmpty)
        let missing = check.observe(#"{"type":"system","subtype":"init"}"#).map(\.kind)
        #expect(missing == ["stream.init.session_id", "stream.init.mcp_servers", "stream.init.slash_commands"])
        #expect(check.observe(#"{"type":"system","subtype":"init"}"#).isEmpty)
        #expect(check.observe(#"{"type":"result","subtype":"success"}"#).map(\.kind) == ["stream.result.result"])
        #expect(check.observe(#"{"type":"assistant","message":{}}"#).map(\.kind) == ["stream.assistant.content"])
        #expect(check.observe("not json").isEmpty)
    }

    @Test func unknownTypesAreOnlyCounted() {
        var check = ClaudeStreamCheck()
        #expect(check.observe(#"{"type":"brand_new_thing"}"#).isEmpty)
        #expect(check.unknownTypes == ["brand_new_thing"])
    }

    @Test func theBridgeTellsEachProblemOnceAndSavesIt() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("bridge-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let bridge = ClaudeBridge(stateFile: file)
        let told = Told()
        bridge.onProblem = { told.add($0.text) }
        bridge.adopt(caps())
        bridge.reportDrift(kind: "stream.x", what: "something")
        bridge.reportDrift(kind: "stream.x", what: "something")
        #expect(told.all.count == 1)
        #expect(told.all[0].contains("Claude Code 2.1.346 no longer reports something"))
        let data = try Data(contentsOf: file)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let state = try decoder.decode(ClaudeBridge.State.self, from: data)
        #expect(state.capabilities?.versionLabel == "2.1.346")
        #expect(state.problems.map(\.kind) == ["stream.x"])
    }

    @Test func aChangedMCPListIsADrift() {
        let bridge = ClaudeBridge()
        #expect(ClaudeConnectors.parse("Checking MCP server health…\n\n", bridge: bridge).isEmpty)
        #expect(bridge.problems.isEmpty)
        #expect(ClaudeConnectors.parse("Checking MCP server health…\n\n| figma | connected |\n", bridge: bridge).isEmpty)
        #expect(bridge.problems.map(\.kind) == ["mcp.list"])
    }
}

final class Told: @unchecked Sendable {
    private let lock = NSLock()
    private var texts: [String] = []
    func add(_ t: String) { lock.withLock { texts.append(t) } }
    var all: [String] { lock.withLock { texts } }
}

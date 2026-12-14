import Foundation
import Testing
@testable import KBCore

/// The contract with the Claude Code CLI: what MindWheel reads from it, checked on output recorded from real versions
/// (`python3 scripts/claude_contract.py record` adds a version) and, with `MINDWHEEL_LIVE_CLAUDE=1`, on the installed
/// `claude` itself. A failure here means Claude Code changed something MindWheel relies on.
@Suite struct ClaudeContractTests {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/claude")

    static var versions: [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: fixtures, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.hasDirectoryPath || FileManager.default.fileExists(atPath: $0.appendingPathComponent("session.jsonl").path) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    @Test func theTestedVersionHasFixtures() {
        let tested = ClaudeCapabilities.tested.map(String.init).joined(separator: ".")
        #expect(Self.versions.map(\.lastPathComponent).contains(tested), "ClaudeCapabilities.tested names a version without fixtures")
    }

    @Test(arguments: versions) func recordedVersionHolds(_ folder: URL) throws {
        for problem in try Self.check(folder) { Issue.record("\(folder.lastPathComponent): \(problem)") }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MINDWHEEL_LIVE_CLAUDE"] == "1"))
    func installedClaudeHolds() throws {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("claude-contract-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: out) }
        let script = Self.fixtures.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("scripts/claude_contract.py")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["python3", script.path, "record", "--out", out.path]
        try p.run()
        p.waitUntilExit()
        let folders = (try? FileManager.default.contentsOfDirectory(at: out, includingPropertiesForKeys: nil)) ?? []
        let folder = try #require(folders.first, "the probe recorded nothing")
        #expect(p.terminationStatus == 0, "the probe found the contract broken; run scripts/claude_contract.py check")
        for problem in try Self.check(folder) { Issue.record("installed \(folder.lastPathComponent): \(problem)") }
    }

    /// Everything MindWheel reads from one recorded version, as a list of what no longer holds.
    static func check(_ folder: URL) throws -> [String] {
        var problems: [String] = []
        let read = { (name: String) in (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? "" }

        let caps = ClaudeCapabilities(path: "claude", versionText: read("version.txt"), help: read("help.txt"))
        if caps.version.map({ $0.map(String.init).joined(separator: ".") }) != folder.lastPathComponent {
            problems.append("claude --version doesn't parse as \(folder.lastPathComponent)")
        }
        if caps.options.isEmpty { problems.append("claude --help lists no options MindWheel can read") }
        problems += caps.missingRequired.map { "the help has no \($0)" }
        problems += caps.missingOptional.map { "the help has no \($0.option)" }

        if ClaudeConnectors.parse(read("mcp-list.txt"), bridge: nil).isEmpty { problems.append("claude mcp list parses to no servers") }

        var lines: [ClaudeStreamLine] = []
        var check = ClaudeStreamCheck()
        for line in read("session.jsonl").split(separator: "\n").map(String.init) {
            problems += check.observe(line).map { "stream drift \($0.kind): \($0.what)" }
            lines += ClaudeStreamLine.parse(line)
        }
        if !lines.contains(where: { if case .initialized = $0 { true } else { false } }) { problems.append("no init line with a session id") }
        if !lines.contains(where: { if case .connectors(let c) = $0 { !c.isEmpty } else { false } }) { problems.append("init carries no connector status") }
        if !lines.contains(where: { if case .commands(let c) = $0 { c.contains("contract-probe:contract-probe") } else { false } }) {
            problems.append("--plugin-dir's skill isn't in slash_commands")
        }
        let results = lines.compactMap { if case .result(let text, let isError) = $0 { (text, isError) } else { nil } }
        if results.count != 4 { problems.append("\(results.count) turn results instead of 4") }
        if results.contains(where: \.1) { problems.append("a turn ended in an error") }
        if results.first?.0.trimmingCharacters(in: .whitespacesAndNewlines) != "OK" { problems.append("the warm-up didn't answer OK") }
        if !results.contains(where: { $0.0.lowercased().contains("banana") }) { problems.append("the Read turn's reply is missing") }
        if !(results.last?.0.lowercased().contains("mango") ?? false) { problems.append("the SessionStart hook's context didn't reach the session") }
        if !lines.contains(where: { if case .toolDetail(let name, let summary) = $0 { name == "Read" && summary.contains("probe.txt") } else { false } }) {
            problems.append("no Read tool step")
        }
        if !lines.contains(where: { if case .denied(let d) = $0 { d.contains { $0.hasPrefix("Write") } } else { false } }) {
            problems.append("the refused Write isn't in permission_denials")
        }
        if !lines.contains(where: { if case .usage = $0 { true } else { false } }) { problems.append("no usage from rate_limit_event") }
        return problems
    }

    /// A session fed the recorded output reports what the app shows: the session, each turn's reply, the refusal.
    @Test func aSessionReplaysTheRecording() async throws {
        let folder = try #require(Self.versions.last)
        let text = try String(contentsOf: folder.appendingPathComponent("session.jsonl"), encoding: .utf8)
        let process = ReplayProcess(lines: text.split(separator: "\n").map(String.init))
        let bridge = ClaudeBridge()
        let session = ClaudeSession(process: process, bridge: bridge)
        try session.start()
        for _ in 0..<4 { session.send("turn") }
        var replies: [String] = []
        var started = false
        var denied: [String] = []
        for await event in session.events {
            switch event {
            case .sessionStarted: started = true
            case .turnResult(let text, _, _): replies.append(text)
            case .denied(let d): denied += d
            default: break
            }
        }
        #expect(started)
        #expect(replies.count == 4)
        #expect(denied.contains { $0.hasPrefix("Write") })
        #expect(bridge.problems.isEmpty)
    }
}

/// Writes the recorded lines out one turn at a time, as the CLI does after each user message.
final class ReplayProcess: ClaudeProcess, @unchecked Sendable {
    private var turns: [[String]]
    private var onLine: (@Sendable (String) -> Void)?
    private var onExit: (@Sendable (Int32) -> Void)?
    private let lock = NSLock()

    init(lines: [String]) {
        var turns: [[String]] = [[]]
        for line in lines {
            turns[turns.count - 1].append(line)
            if line.contains("\"type\": \"result\"") || line.contains("\"type\":\"result\"") { turns.append([]) }
        }
        self.turns = turns.filter { !$0.isEmpty }
    }

    func start(onLine: @escaping @Sendable (String) -> Void, onStderr: @escaping @Sendable (String) -> Void,
               onExit: @escaping @Sendable (Int32) -> Void) throws {
        lock.withLock {
            self.onLine = onLine
            self.onExit = onExit
        }
    }

    func write(_ line: String) throws {
        let (next, done, emit, exit) = lock.withLock { () -> ([String], Bool, (@Sendable (String) -> Void)?, (@Sendable (Int32) -> Void)?) in
            let next = turns.isEmpty ? [] : turns.removeFirst()
            return (next, turns.isEmpty, onLine, onExit)
        }
        DispatchQueue.global().async {
            for l in next { emit?(l) }
            if done { exit?(0) }
        }
    }

    func terminate() {}
}

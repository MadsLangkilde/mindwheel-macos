import Foundation
import Testing
@testable import KBCore

@Suite struct ClaudeDesktopLinkTests {
    let entry = ClaudeDesktopLink.entry(python: "/usr/bin/python3", pluginRoot: "/A/plugin", kbRoot: "/K")

    func object(_ data: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func addsItToANewConfig() throws {
        for start in [nil, Data(), Data(" \n".utf8)] {
            let out = try object(try ClaudeDesktopLink.merged(start, entry: entry))
            let server = try #require((out["mcpServers"] as? [String: Any])?["mindwheel"] as? [String: Any])
            #expect(server["command"] as? String == "/usr/bin/python3")
            #expect(server["args"] as? [String] == ["/A/plugin/scripts/kb.py", "mcp"])
            #expect((server["env"] as? [String: String])?["KB_ROOT"] == "/K")
        }
    }

    @Test func keepsEverythingElse() throws {
        let existing = Data(#"{"globalShortcut": "Cmd+K", "mcpServers": {"other": {"command": "x"}, "mindwheel": {"command": "old"}}}"#.utf8)
        let out = try object(try ClaudeDesktopLink.merged(existing, entry: entry))
        #expect(out["globalShortcut"] as? String == "Cmd+K")
        let servers = try #require(out["mcpServers"] as? [String: Any])
        #expect((servers["other"] as? [String: Any])?["command"] as? String == "x")
        #expect((servers["mindwheel"] as? [String: Any])?["command"] as? String == "/usr/bin/python3")
        #expect(ClaudeDesktopLink.isLinked(try ClaudeDesktopLink.merged(existing, entry: entry)))
    }

    @Test func leavesABrokenFileAlone() {
        #expect(throws: ClaudeDesktopLink.MergeError.unreadable) { try ClaudeDesktopLink.merged(Data("{nope".utf8), entry: entry) }
        #expect(throws: ClaudeDesktopLink.MergeError.unreadable) { try ClaudeDesktopLink.merged(Data("[1]".utf8), entry: entry) }
        #expect(!ClaudeDesktopLink.isLinked(Data("{nope".utf8)))
        #expect(!ClaudeDesktopLink.isLinked(nil))
    }

    @Test func handsOverOnlyWhenClaudeCodeCan() {
        let many = (1...20).map { "  --opt-\(String(repeating: "a", count: $0))  x" }.joined(separator: "\n")
        let with = ClaudeCapabilities(path: "/c", versionText: "2.1.346 (Claude Code)", help: many + "\n  --desktop  Open in the Claude Desktop app instead")
        let without = ClaudeCapabilities(path: "/c", versionText: "2.1.346 (Claude Code)", help: many)
        let unknown = ClaudeCapabilities(path: "/c", versionText: "2.1.346 (Claude Code)", help: "")
        #expect(ClaudeDesktopLink.handoffArguments(sessionID: "s1", capabilities: with) == ["--resume", "s1", "--desktop"])
        #expect(ClaudeDesktopLink.handoffArguments(sessionID: "s1", capabilities: without) == nil)
        #expect(ClaudeDesktopLink.handoffArguments(sessionID: "s1", capabilities: unknown) == nil)
        #expect(ClaudeDesktopLink.handoffArguments(sessionID: "s1", capabilities: nil) == nil)
    }

    @Test func theHandoffRunsInATerminal() {
        let run = ClaudeDesktopLink.inTerminal("/bin/claude", ["--resume", "s1", "--desktop"])
        #expect(run.executable == "/usr/bin/script")
        #expect(run.arguments == ["-q", "/dev/null", "/bin/claude", "--resume", "s1", "--desktop"])
    }

    @Test func handoffOutputLosesTerminalCodes() {
        let raw = "^D\u{1B}[0m\u{1B}[31m\u{1B}[31mNo session found with ID x.\u{1B}[39m\u{1B}[0m\r\n"
        #expect(ClaudeDesktopLink.plainOutput(raw) == "No session found with ID x.")
    }
}

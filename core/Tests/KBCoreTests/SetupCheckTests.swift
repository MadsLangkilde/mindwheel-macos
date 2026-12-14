import Foundation
import Testing
@testable import KBCore

@Suite struct SetupCheckTests {
    @Test func parsesTheDoctor() {
        let out = #"{"ok": false, "checks": [{"id": "python", "title": "Python", "status": "ok", "detail": "3.12", "fix": ""}, {"id": "claude.auth", "title": "Signed in to Claude", "status": "fail", "detail": "not signed in", "fix": "Run `claude auth login`"}, {"id": "mcp", "title": "Tools (MCP)", "status": "warn", "detail": "1 of 2 connected", "fix": ""}]}"#
        let c = SetupCheck.parse(CommandResult(status: 1, stdout: out, stderr: ""))
        #expect(c.items.map(\.id) == ["python", "claude.auth", "mcp"])
        #expect(c.items[1].status == .fail)
        #expect(c.failures == 1 && c.warnings == 1)
        #expect(c.summary == "1 to fix, 1 to look at.")
    }

    @Test func aDoctorThatCantRunIsOneFailure() {
        let c = SetupCheck.parse(CommandResult(status: 127, stdout: "", stderr: "env: python3: No such file or directory"))
        #expect(c.items.count == 1)
        #expect(c.items[0].status == .fail)
        #expect(c.items[0].detail.contains("python3"))
        #expect(c.items[0].fix.contains("xcode-select"))
    }

    @Test func summaries() {
        #expect(SetupCheck(items: []).summary == "Everything is in place.")
        #expect(SetupCheck(items: [.init(id: "a", title: "A", status: .warn)]).summary == "1 to look at, nothing blocking.")
        #expect(SetupCheck(items: [.init(id: "a", title: "A", status: .fail)]).summary == "1 to fix.")
    }

    @Test func bundlePath() {
        #expect(SetupCheck.bundlePath(CommandResult(status: 0, stdout: #"{"bundle": "/x/MindWheel-diagnostics.zip"}"#, stderr: "")) == "/x/MindWheel-diagnostics.zip")
        #expect(SetupCheck.bundlePath(CommandResult(status: 1, stdout: "", stderr: "boom")) == nil)
    }

    @Test func theAppsClaudeIsTheOneChecked() async {
        let runner = RecordingRunner()
        let cli = KBCLI(pluginRoot: URL(fileURLWithPath: "/p"), kbRoot: URL(fileURLWithPath: "/k"), environment: [:], runner: runner)
        _ = await cli.setupCheck(deep: true, claude: URL(fileURLWithPath: "/opt/claude"))
        #expect(runner.last?.env["MINDWHEEL_CLAUDE"] == "/opt/claude")
        #expect(runner.last?.args.suffix(3) == ["doctor", "--json", "--deep"])
    }
}

final class RecordingRunner: CommandRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var _last: (args: [String], env: [String: String])?
    var last: (args: [String], env: [String: String])? { lock.withLock { _last } }

    func run(executable: URL, arguments: [String], environment: [String: String], stdin: String?, currentDirectory: URL?) async -> CommandResult {
        lock.withLock { _last = (arguments, environment) }
        return CommandResult(status: 0, stdout: #"{"checks": []}"#, stderr: "")
    }
}

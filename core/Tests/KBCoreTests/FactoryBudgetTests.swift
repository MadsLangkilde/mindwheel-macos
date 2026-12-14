import Foundation
import Testing
@testable import KBCore

@Suite struct FactoryBudgetTests {
    @Test func addsUpWhatSessionsUse() {
        var run = FactoryRun(endsAt: nil)
        let first = run.account(["a": 1.0, "b": 0.5])
        let second = run.account(["a": 1.5])
        let same = run.account(["a": 1.5])
        #expect(first && second && !same)
        // b's process restarted and counts from zero again.
        run.account(["b": 0.25])
        #expect(abs((run.spentUSD ?? 0) - 2.25) < 0.0001)
        #expect(!run.overBudget(nil))
        #expect(!run.overBudget(3))
        #expect(run.overBudget(2))
        run.pastBudget = true
        #expect(!run.overBudget(2))
    }

    @Test func readsTheCostOfAResult() {
        #expect(ClaudeStreamLine.cost(#"{"type":"result","subtype":"success","total_cost_usd":0.0079}"#) == 0.0079)
        #expect(ClaudeStreamLine.cost(#"{"type":"assistant","total_cost_usd":1}"#) == nil)
        #expect(ClaudeStreamLine.cost(#"{"type":"result"}"#) == nil)
    }

    @Test func theFixturesReportACost() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/claude/\(ClaudeCapabilities.tested.map(String.init).joined(separator: "."))/session.jsonl")
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(lines.contains { ClaudeStreamLine.cost($0) != nil })
    }

    @Test func thePolicysToolsGoIntoTheLaunch() throws {
        var l = ClaudeLaunch(executable: URL(fileURLWithPath: "/c"), pluginRoot: "/p", systemPrompt: "x", sessionID: "s",
                             resume: false, model: "", workingDirectory: URL(fileURLWithPath: "/w"), allowedTools: ["Read"])
        l.disallowedTools = ["AskUserQuestion"]
        l.policy = try #require(MindWheelPolicy.parse(Data(#"{"tools": {"allow": ["Grep", "Read"], "deny": ["WebFetch"]}}"#.utf8)))
        let args = l.arguments
        let allowed = try #require(args.firstIndex(of: "--allowedTools"))
        #expect(args[allowed + 1] == "Read Grep")
        let denied = try #require(args.firstIndex(of: "--disallowedTools"))
        #expect(args[denied + 1] == "AskUserQuestion WebFetch")
    }
}

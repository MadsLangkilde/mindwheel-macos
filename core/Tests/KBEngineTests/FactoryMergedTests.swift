import Foundation
import KBCore
import Testing
@testable import KBEngine

@Suite struct FactoryMergedTests {
    private let idle = FactoryDecisions.SessionView(exists: true)

    @Test func aMergedPullRequestFinishesTheTaskWhateverIsLeft() {
        var l = WorkLanding(state: .mergedElsewhere, branch: "feature/x", main: "main",
                            pr: WorkPR(number: 4, state: .merged, head: "feature/x", base: "main"), unpushed: 2, uncommitted: true)
        #expect(FactoryDecisions.merged(session: idle, landing: l, hasOpenQuestion: true) == "Merged into main")
        #expect(FactoryDecisions.merged(session: .init(exists: true, busy: true), landing: l, hasOpenQuestion: false) == nil)
        l.pr = WorkPR(number: 4, state: .merged, head: "feature/x", base: "release")
        #expect(FactoryDecisions.merged(session: idle, landing: l, hasOpenQuestion: false) == nil)
    }

    @Test func codeInMainWithoutAPullRequestStillNeedsNothingLeft() {
        let clean = WorkLanding(state: .main, main: "main")
        #expect(FactoryDecisions.merged(session: idle, landing: clean, hasOpenQuestion: false) == "Merged into main")
        #expect(FactoryDecisions.merged(session: idle, landing: clean, hasOpenQuestion: true) == nil)
        let left = WorkLanding(state: .main, main: "main", unpushed: 1)
        #expect(FactoryDecisions.merged(session: idle, landing: left, hasOpenQuestion: false) == nil)
    }

    @MainActor @Test func worktreesAreNotHiddenFolders() {
        #expect(!MindWheelEngine.hidden(["/", "Users", "me", "app", ".claude", "worktrees", "x", "mock.png"]))
        #expect(!MindWheelEngine.hidden(["/", "Users", "me", "app", ".worktrees", "x", "mock.html"]))
        #expect(MindWheelEngine.hidden(["/", "Users", "me", ".ssh", "id.png"]))
        #expect(MindWheelEngine.hidden(["/", "Users", "me", "app", ".claude", "settings", "a.png"]))
    }
}

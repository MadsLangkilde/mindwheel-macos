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
        // Merged into the branch the team merges to: its part is done.
        l.pr = WorkPR(number: 4, state: .merged, head: "feature/x", base: "release")
        #expect(FactoryDecisions.merged(session: idle, landing: l, hasOpenQuestion: false) == "Merged into release")
        // Merged into another task's branch whose pull request is still open: it waits for that one.
        l.after = WorkPR(number: 5, state: .open, head: "release", base: "main")
        #expect(FactoryDecisions.merged(session: idle, landing: l, hasOpenQuestion: false) == nil)
    }

    @Test func aPullRequestMergedIntoAnOpenPullRequestsBranchWaitsForThatOne() {
        let stacked = WorkPR(number: 6, state: .merged, head: "wi/6", base: "wi/5")
        let under = WorkPR(number: 5, state: .open, head: "wi/5", base: "main")
        var f = WorkLanding.Facts(main: "main", branch: "wi/6", prs: [stacked], all: [stacked, under])
        var l = WorkLanding.decide(f)
        #expect(l.state == .mergedElsewhere && l.after?.number == 5)
        #expect(l.detail.contains("#5"))
        f.all = [stacked, WorkPR(number: 5, state: .closed, head: "wi/5", base: "main")]
        l = WorkLanding.decide(f)
        #expect(l.state == .mergedElsewhere && l.after == nil)
    }

    @Test func aSquashMergeWithoutAPullRequestIsInMain() {
        var f = WorkLanding.Facts(main: "main", branch: "wi/7", ahead: 3, pushed: false, unpushed: 0)
        #expect(WorkLanding.decide(f).state == .local)
        f.squashedIntoMain = true
        #expect(WorkLanding.decide(f).state == .main)
        #expect(FactoryDecisions.merged(session: idle, landing: WorkLanding.decide(f), hasOpenQuestion: false) == "Merged into main")
    }

    @Test func theMergedQuestionsAnswersAndYesNoButtons() {
        #expect(FactoryQuestion.movesToDone("Move to Done") == true)
        #expect(FactoryQuestion.movesToDone("yes") == true)
        #expect(FactoryQuestion.movesToDone("Keep in review") == false)
        #expect(FactoryQuestion.movesToDone("No.") == false)
        #expect(FactoryQuestion.movesToDone("Only once QA signed off") == nil)
        #expect(FactoryQuestion.yesNoOptions("Should I open the pull request now?") == ["Yes", "No"])
        #expect(FactoryQuestion.yesNoOptions("The tests pass. OK to merge?") == ["Yes", "No"])
        #expect(FactoryQuestion.yesNoOptions("Do you want Postgres or SQLite?") == [])
        #expect(FactoryQuestion.yesNoOptions("Which colour should it be?") == [])
        #expect(FactoryQuestion.yesNoOptions("I'll carry on.") == [])
        let ask = FactoryDecisions.mergedQuestion(item: 7, title: "Login", reason: "Merged into main")
        #expect(ask.text == "#7 “Login” is merged into main. Move it to Done?")
        #expect(ask.options == ["Move to Done", "Keep in review"])
    }

    @Test func keptInReviewStaysThereUntilTheUserMovesIt() {
        var t = FactoryTask(workItem: 7, title: "x", scope: "a", sessionID: "s")
        let main = WorkLanding(state: .main, main: "main")
        #expect(FactoryLane.of(t, occupiesSlot: false, waitsOnUser: false, landing: main) == .done)
        t.keptInReview = true
        #expect(FactoryLane.of(t, occupiesSlot: false, waitsOnUser: false, landing: main) == .review)
        #expect(FactoryLane.of(t, occupiesSlot: true, waitsOnUser: false, landing: main) == .working)
        t.doneByUser = true
        #expect(FactoryLane.of(t, occupiesSlot: false, waitsOnUser: false, landing: main) == .done)
    }

    @Test func askBeforeDoneIsOffByDefaultAndSavedLikeTheOtherRules() throws {
        #expect(FactoryRules().askBeforeDone == false)
        let old = try JSONDecoder().decode(FactoryRules.self, from: Data(#"{"scopes": ["a"]}"#.utf8))
        #expect(old.askBeforeDone == false)
        let merged = try FactoryConfig.merge(FactoryRules(), with: ["askBeforeDone": true])
        #expect(merged.askBeforeDone)
        #expect(FactoryConfig.json(merged)["askBeforeDone"]?.bool == true)
        #expect(FactoryConfig.patch(fromAction: ["ask_before_done": true])["askBeforeDone"]?.bool == true)
    }

    @Test func gitFindsASquashMergeOfABranch() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kb-squash-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var env = ProcessInfo.processInfo.environment
        env["GIT_CONFIG_GLOBAL"] = "/dev/null"
        env["GIT_AUTHOR_NAME"] = "T"; env["GIT_AUTHOR_EMAIL"] = "t@x"; env["GIT_COMMITTER_NAME"] = "T"; env["GIT_COMMITTER_EMAIL"] = "t@x"
        func git(_ args: String) async throws {
            let r = await TestShell.run("git -C \(ProjectDetector.shellQuote(dir.path)) \(args)", environment: env, timeout: 30)
            #expect(r.code == 0, "git \(args): \(r.output)")
        }
        func write(_ name: String, _ text: String) throws { try text.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        try await git("init -q -b main")
        try write("a.txt", "one\n")
        try await git("add -A && git -C \(ProjectDetector.shellQuote(dir.path)) commit -qm first")
        try await git("checkout -qb wi/7")
        try write("b.txt", "two\n")
        try await git("add -A && git -C \(ProjectDetector.shellQuote(dir.path)) commit -qm second")
        try write("b.txt", "two\nthree\n")
        try await git("commit -qam third")
        try await git("checkout -qb wi/8 main")
        try write("c.txt", "other\n")
        try await git("add -A && git -C \(ProjectDetector.shellQuote(dir.path)) commit -qm other")
        try await git("checkout -q main")
        try await git("merge --squash -q wi/7 && git -C \(ProjectDetector.shellQuote(dir.path)) commit -qm squashed")

        let repo = try #require(await RepoGit.read(dir.path, fetch: false, environment: env))
        #expect(repo.main == "main")
        #expect(await repo.squashedIntoMain("wi/7", environment: env))
        #expect(await !repo.squashedIntoMain("wi/8", environment: env))
        let facts = await repo.facts([RepoGit.TaskInput(sessionID: "s", workItem: 7, folders: [], texts: ["on wi/7"], remembered: nil)],
                                     prs: [], environment: env)
        let f = try #require(facts.first?.1)
        #expect(f.squashedIntoMain && f.unpushed == 0)
        #expect(WorkLanding.decide(f).state == .main)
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

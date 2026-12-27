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

    @Test func mergeCommitSubjectsNameTheBranchTheyMerged() {
        #expect(WorkLanding.mergedBranch(subject: "Merge branch 'feature/180-title-higher': the title stands higher (#180)") == "feature/180-title-higher")
        #expect(WorkLanding.mergedBranch(subject: "Merge branch 'wi/7' into develop") == "wi/7")
        #expect(WorkLanding.mergedBranch(subject: "Merge pull request #12 from someone/feature/login") == "feature/login")
        #expect(WorkLanding.mergedBranch(subject: "Merge remote-tracking branch 'origin/fix/crash'") == "fix/crash")
        #expect(WorkLanding.mergedBranch(subject: "Merged PR 123: Login") == nil)
        #expect(WorkLanding.mergedBranch(subject: "Fix the bar") == nil)
    }

    @Test func theSessionsWordForItsMergeCommit() {
        #expect(WorkLanding.claimedMergeCommits("merged into main (cccafcd0): the title stands higher on PLAY", main: "main") == ["cccafcd0"])
        #expect(WorkLanding.claimedMergeCommits("done: merged into origin/master — 1a2b3c4d5, pushed", main: "master") == ["1a2b3c4d5"])
        // Main merged into its branch, or merged elsewhere, isn't its work reaching main.
        #expect(WorkLanding.claimedMergeCommits("merged main (abc1234) into feature/169", main: "main").isEmpty)
        #expect(WorkLanding.claimedMergeCommits("merged into develop (1a2b3c4)", main: "main").isEmpty)
        #expect(WorkLanding.claimedMergeCommits("merged into main and pushed; branch removed", main: "main").isEmpty)
        var f = WorkLanding.Facts(main: "main", branch: nil)
        #expect(WorkLanding.decide(f).state == .nothing)
        f.claimedInMain = true
        #expect(WorkLanding.decide(f).state == .main)
        f.prs = [WorkPR(number: 4, state: .open, head: "wi/7", base: "main")]
        #expect(WorkLanding.decide(f).state == .pullRequest)
    }

    @Test func questionsApartFromTheWorkDontHoldItsFinishing() {
        func q(_ checkpoint: String?, _ text: String = "Postgres or SQLite?") -> FactoryQuestion {
            FactoryQuestion(sessionID: "s", workItem: 7, checkpoint: checkpoint, text: text, options: [])
        }
        #expect(!FactoryDecisions.holdsTask(q(FactoryQuestion.knowledgeCheckpoint, "Record it?")))
        #expect(!FactoryDecisions.holdsTask(q(nil, "Should I record this as a decision?")))
        #expect(!FactoryDecisions.holdsTask(q("newWorkItems", "Create a work item: X?")))
        #expect(FactoryDecisions.holdsTask(q("beforeMerge")))
        #expect(FactoryDecisions.holdsTask(q(nil)))
    }

    @Test func theFactoryLooksUpTheTasksStillUnsettled() {
        var run = FactoryRun(endsAt: nil)
        let old = Date().addingTimeInterval(-30 * 86_400)
        var working = FactoryTask(workItem: 1, title: "", scope: "a", sessionID: "w")
        var lately = FactoryTask(workItem: 2, title: "", scope: "a", sessionID: "l")
        lately.finished = Date().addingTimeInterval(-3600)
        var long = FactoryTask(workItem: 3, title: "", scope: "a", sessionID: "o")
        long.finished = old
        var prOpen = FactoryTask(workItem: 4, title: "", scope: "a", sessionID: "p")
        prOpen.finished = old
        working.outcome = "merged into main (1a2b3c4)"
        run.tasks = [working, lately, long, prOpen]
        let known = ["p": WorkLanding(state: .pullRequest, pr: WorkPR(number: 9, state: .open))]
        #expect(FactoryLoop.landingTasks(run, known: known).map(\.workItem) == [1, 2, 4])
        #expect(FactoryLoop.landingTasks(run, known: known.merging(["l": WorkLanding(state: .main)]) { a, _ in a }).map(\.workItem) == [1, 4])
    }

    @Test func aSessionInTheKnowledgeBaseFolderIsLookedUpWhereItWorked() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kb-place-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fm = FileManager.default
        let repo = dir.appendingPathComponent("game").path, copy = dir.appendingPathComponent("game-180").path
        let kb = dir.appendingPathComponent("knowledgebase").path, other = dir.appendingPathComponent("other").path
        try fm.createDirectory(atPath: repo + "/.git", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: other + "/.git", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: kb, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: copy, withIntermediateDirectories: true)
        try "gitdir: \(repo)/.git/worktrees/game-180\n".write(toFile: copy + "/.git", atomically: true, encoding: .utf8)
        let isRepo = { (p: String) in ForeignFolders.repository(of: p) != nil }
        func place(_ wd: String, _ reported: [String], scope: [String] = []) -> String {
            LandingTracker.repoFolder(workingDirectory: wd, reported: reported, scopeFolders: scope, isRepo: isRepo)
        }
        #expect(place(kb, [copy]) == copy)
        #expect(place(repo, []) == repo)
        #expect(place(kb, [], scope: [kb, other]) == other)
        #expect(place(kb, []) == kb)
        // Its copy removed after the merge: the repository it was a copy of.
        try fm.removeItem(atPath: copy)
        #expect(ForeignFolders.real(place(kb, [copy])) == ForeignFolders.real(repo))
    }

    @Test func gitFindsWorkMergedIntoMainAfterItsBranchIsGone() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kb-gone-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var env = ProcessInfo.processInfo.environment
        env["GIT_CONFIG_GLOBAL"] = "/dev/null"
        env["GIT_AUTHOR_NAME"] = "T"; env["GIT_AUTHOR_EMAIL"] = "t@x"; env["GIT_COMMITTER_NAME"] = "T"; env["GIT_COMMITTER_EMAIL"] = "t@x"
        let q = ProjectDetector.shellQuote(dir.path)
        func git(_ args: String) async throws -> String {
            let r = await TestShell.run("git -C \(q) \(args)", environment: env, timeout: 30)
            #expect(r.code == 0, "git \(args): \(r.output)")
            return r.output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func write(_ name: String, _ text: String) throws { try text.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        _ = try await git("init -q -b main")
        try write("a.txt", "one\n")
        _ = try await git("add -A && git -C \(q) commit -qm first")
        let first = try await git("rev-parse HEAD")
        // #180 merged with a merge commit, its branch deleted before MindWheel saw it.
        _ = try await git("checkout -qb feature/180-title-higher")
        try write("b.txt", "two\n")
        _ = try await git("add -A && git -C \(q) commit -qm 'Title higher (#180)'")
        _ = try await git("checkout -q main")
        _ = try await git("merge --no-ff -q feature/180-title-higher -m \"Merge branch 'feature/180-title-higher': title higher (#180)\"")
        _ = try await git("branch -qD feature/180-title-higher")
        // #181 fast-forwarded into main, its branch deleted: only its report names the commit.
        _ = try await git("checkout -qb feature/181-straps")
        try write("c.txt", "three\n")
        _ = try await git("add -A && git -C \(q) commit -qm 'Straps (#181)'")
        _ = try await git("checkout -q main")
        _ = try await git("merge --ff-only -q feature/181-straps")
        let ff = try await git("rev-parse --short=8 HEAD")
        _ = try await git("branch -qD feature/181-straps")

        let repo = try #require(await RepoGit.read(dir.path, fetch: false, environment: env))
        #expect(repo.merged["feature/180-title-higher"] != nil)
        let hour = Date().addingTimeInterval(-3600)
        let inputs = [
            RepoGit.TaskInput(sessionID: "180", workItem: 180, folders: [], texts: ["Committed on feature/180-title-higher"], remembered: nil),
            RepoGit.TaskInput(sessionID: "182", workItem: 182, folders: [], texts: ["Merged main (with feature/180-title-higher) into my branch"],
                              remembered: nil),
            RepoGit.TaskInput(sessionID: "181", workItem: 181, folders: [], texts: [], remembered: nil,
                              claims: ["merged into main (\(ff))"], since: hour),
            RepoGit.TaskInput(sessionID: "old", workItem: 183, folders: [], texts: [], remembered: nil,
                              claims: ["merged into main (\(first.prefix(8)))"], since: Date().addingTimeInterval(600)),
        ]
        let facts = Dictionary(uniqueKeysWithValues: await repo.facts(inputs, prs: [], environment: env))
        let f180 = try #require(facts["180"])
        #expect(f180.branch == "feature/180-title-higher" && f180.mergedByGit)
        #expect(WorkLanding.decide(f180).state == .main)
        #expect(WorkLanding.decide(try #require(facts["182"])).state != .main, "another task's merged branch isn't its own")
        #expect(WorkLanding.decide(try #require(facts["181"])).state == .main)
        #expect(WorkLanding.decide(try #require(facts["old"])).state != .main, "a commit from before its work started isn't its")
        #expect(FactoryDecisions.merged(session: idle, landing: WorkLanding.decide(f180), hasOpenQuestion: false) == "Merged into main")
    }

    @Test func aSessionAboutTheFactoryCollectsTheListUntilItIsHandedOver() {
        let rules = FactoryLoop.sessionRules(Factory(name: "Line"))
        #expect(rules.contains("that isn't a task yet"))
        #expect(rules.contains("Create no work items"))
        #expect(rules.contains("Only then queue them, once"))
        #expect(rules.contains("never items that are done"))
    }

    @MainActor @Test func worktreesAreNotHiddenFolders() {
        #expect(!MindWheelEngine.hidden(["/", "Users", "me", "app", ".claude", "worktrees", "x", "mock.png"]))
        #expect(!MindWheelEngine.hidden(["/", "Users", "me", "app", ".worktrees", "x", "mock.html"]))
        #expect(MindWheelEngine.hidden(["/", "Users", "me", ".ssh", "id.png"]))
        #expect(MindWheelEngine.hidden(["/", "Users", "me", "app", ".claude", "settings", "a.png"]))
    }
}

@Suite struct FactoryKnowledgeAskTests {
    @Test func aSessionThatAsksAgainIsToldAgainAFewTimes() {
        let first = UUID(), second = UUID()
        #expect(FactoryDecisions.knowledgeAsk(reply: first, told: [], held: false) == (true, true))
        #expect(FactoryDecisions.knowledgeAsk(reply: first, told: [first], held: true) == (false, false))
        // The same question in a later reply: told again, the user's copy stays the one.
        #expect(FactoryDecisions.knowledgeAsk(reply: second, told: [first], held: true) == (false, true))
        let told = (0..<FactoryDecisions.knowledgeRetells).map { _ in UUID() }
        #expect(FactoryDecisions.knowledgeAsk(reply: UUID(), told: told, held: true) == (false, false))
    }
}

import Foundation
import KBCore

/// The factory loop's decisions, apart from the sessions and tracker they look at: the host gathers what each
/// session shows (busy, archived, its work stage) and these say what follows. `FactoryRules`, `FactoryPicker` and
/// `FactoryRun` (KBCore) hold the rest.
public enum FactoryDecisions {
    /// What the loop knows about a task's session right now.
    public struct SessionView: Equatable, Sendable {
        public var exists: Bool
        public var busy: Bool
        public var archived: Bool
        /// The session's work badge: its pull request's stage, else its work item's.
        public var work: SessionStatus?

        public init(exists: Bool, busy: Bool = false, archived: Bool = false, work: SessionStatus? = nil) {
            self.exists = exists
            self.busy = busy
            self.archived = archived
            self.work = work
        }
    }

    /// Work stages after which a task no longer takes a place: its pull request is open and moving.
    public static let releasesSlot: Set<SessionStatus> = [.inReview, .reviewing, .approved, .readyToComplete, .completing, .building,
                                                          .buildQueued, .comments, .draft, .inPR]

    /// Whether the task still takes one of the factory's places: it does until its pull request is open and the
    /// session has nothing left to do or answer.
    public static func occupiesSlot(_ t: FactoryTask, session: SessionView, hasOpenQuestion: Bool) -> Bool {
        guard t.isActive, session.exists else { return false }
        if session.busy || hasOpenQuestion { return true }
        // It logged its part done (a pushed branch when PRs are off), or its work is merged and kept in review.
        if t.outcome != nil || t.keptInReview == true { return false }
        guard let work = session.work else { return true }
        return !releasesSlot.contains(work)
    }

    /// Why an active task has finished, or nil while it hasn't.
    public static func outcome(session: SessionView, stage: TrackerBacklog.Stage?) -> String? {
        guard session.exists else { return "Session deleted" }
        if session.archived { return "Session archived" }
        // Whatever the tracker says, a session still at work isn't done.
        if session.busy { return nil }
        if session.work == .done || session.work == .resolved || stage == .resolved || stage == .done { return "Resolved" }
        return nil
    }

    /// Why an active task is finished by where its code is: its pull request merged (into the default branch, or into
    /// the branch it targets when that isn't waiting in a pull request of its own), or its code in the default branch
    /// with nothing of it left on this computer while its session has nothing to do or answer.
    public static func merged(session: SessionView, landing: WorkLanding?, hasOpenQuestion: Bool) -> String? {
        guard session.exists, !session.busy, let l = landing else { return nil }
        // Its pull request merged into the default branch: done, whatever is left in its copy or asked meanwhile.
        if prMergedIntoMain(l) { return "Merged into \(l.main)" }
        // Merged into the branch the team merges to (a develop or release branch): its part is done. Merged into
        // another task's branch, it waits for that one's pull request.
        if l.state == .mergedElsewhere, l.after == nil, let base = l.pr?.base, !base.isEmpty { return "Merged into \(base)" }
        guard !hasOpenQuestion, l.inMain, l.unpushed == 0, !l.uncommitted else { return nil }
        return "Merged into \(l.main)"
    }

    /// The task's pull request is merged into the default branch.
    public static func prMergedIntoMain(_ l: WorkLanding) -> Bool {
        guard let pr = l.pr, pr.state == .merged else { return false }
        return pr.base.isEmpty || pr.base == l.main || l.inMain
    }

    /// What the session hears when the factory finished its task because the work is merged.
    public static func mergedNote(item: Int, main: String) -> String {
        "Your work on #\(item) is merged into \(main) and nothing of it is left open, so the factory marked it done. Close it out the way this project does (the work item's state, its tasks, the branch), without asking, and reply in one line. If something is still left, say what and carry on with it."
    }

    /// With `askBeforeDone`: the factory's question whether a merged task moves to Done, with buttons and room for
    /// the user's own answer.
    public static func mergedQuestion(item: Int, title: String, reason: String) -> (text: String, options: [String]) {
        ("#\(item) “\(title)” is \(reason.prefix(1).lowercased() + reason.dropFirst()). Move it to Done?",
         [FactoryQuestion.moveToDone, FactoryQuestion.keepInReview])
    }

    /// Whether a question keeps a task's place or holds back its finishing: all but the factory's own question
    /// about moving merged work to Done, and those about something apart from the task's work (filing knowledge, a
    /// new work item), which wait for the user without holding it.
    public static func holdsTask(_ q: FactoryQuestion) -> Bool { q.isOpen && !q.asksAboutMerged && !q.standsApart }

    /// Times a session is told to carry on past its questions about filing knowledge: one that keeps asking after
    /// that is left to the user.
    public static let knowledgeRetells = 3

    /// What the factory does with a reply of a task's session (or one of its crew) that waits only on whether to
    /// file something in the knowledge base: the first time it takes the question to the user (`add`) and tells the
    /// session to carry on (`tell`). A session that asks again in a later reply is told again, without a second copy
    /// of a question the user already has (`held`). A reply already told about is left.
    public static func knowledgeAsk(reply: UUID, told: [UUID], held: Bool) -> (add: Bool, tell: Bool) {
        guard !told.contains(reply), told.count < knowledgeRetells else { return (false, false) }
        return (!held, true)
    }

    /// Whether the factory asks the user to review a task's pull request: it opens them but leaves completing them to
    /// the user, the pull request is open and not a draft, and the user hasn't left it to someone else.
    public static func asksReview(_ t: FactoryTask, rules: FactoryRules, landing: WorkLanding?, busy: Bool) -> Bool {
        guard rules.openPRs, !rules.completePRs, t.reviewLeft != true, !busy, let l = landing, l.waitsToMerge,
              let pr = l.pr, pr.state == .open else { return false }
        return true
    }

    public static let reviewOptions = ["Approve and complete", "Ask for changes", "Review it with Claude", "Someone else reviews it"]

    /// The run's time is up.
    public static func timeIsUp(_ run: FactoryRun, now: Date = Date()) -> Bool {
        guard run.status == .running, let end = run.endsAt else { return false }
        return now >= end
    }

    /// A winding-down run stops once none of its active sessions is busy.
    public static func windDownComplete(_ run: FactoryRun, anyBusy: Bool) -> Bool {
        run.status == .windingDown && !anyBusy
    }

    /// Whether another task may start: fewer places taken than the rules allow.
    public static func hasFreeSlot(occupied: Int, rules: FactoryRules) -> Bool { occupied < rules.maxParallel }

    /// How many of Up next's first items it starts within moments: one per free place while it takes new work and no
    /// usage limit holds it back.
    public static func startingNext(occupied: Int, rules: FactoryRules, takesNewWork: Bool, limited: Bool, waiting: Int) -> Int {
        guard takesNewWork, !limited else { return 0 }
        return min(max(0, rules.maxParallel - occupied), waiting)
    }

    /// Work items this factory must not take: its own tasks and skips, ones being assigned, ones with a live session,
    /// and other running factories' tasks.
    public static func excluded(run: FactoryRun?, assigning: Set<Int>, withLiveSession: Set<Int>, otherFactories: [Factory]) -> Set<Int> {
        var exclude = Set(run?.tasks.map(\.workItem) ?? []).union(run?.skipped ?? []).union(assigning).union(withLiveSession)
        for other in otherFactories { exclude.formUnion(other.run?.activeTasks.map(\.workItem) ?? []) }
        return exclude
    }
}

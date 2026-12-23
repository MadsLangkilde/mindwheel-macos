import Foundation
import KBCore

/// `stats.summary`: what happened each day, counted from what the engine keeps (docs/remote-api.md, "Statistics"),
/// in what a scope shows (`ScopeFilter`). The answer is kept for `maxAge` per days and scope, and callers asking while
/// it is counted wait for the same count.
@MainActor
public final class StatsCenter {
    unowned let engine: MindWheelEngine
    public var maxAge: TimeInterval = 60
    public var now: () -> Date = Date.init
    public var calendar = Calendar.current
    private var cached: [String: (at: Date, value: JSONValue)] = [:]
    private var counting: [String: Task<JSONValue, Never>] = [:]

    init(engine: MindWheelEngine) {
        self.engine = engine
    }

    public func summary(days raw: Int?, filter: ScopeFilter = .everything) async -> JSONValue {
        let days = ActivityStats.dayCount(raw)
        let key = "\(days)|\(filter.key)"
        let now = now()
        if let c = cached[key], now.timeIntervalSince(c.at) < maxAge, now >= c.at { return c.value }
        if let t = counting[key] { return await t.value }
        let found = gather(since: ActivityStats.start(days: days, now: now, calendar: calendar), filter: filter)
        let calendar = calendar
        let task = Task.detached(priority: .utility) { () -> JSONValue in
            var events = found.events
            events[.questionsAnswered] = ActivityStats.answers(found.sent, factory: found.factoryAnswers)
            return ActivityStats.count(events, days: days, now: now, calendar: calendar).json
        }
        counting[key] = task
        let value = await task.value
        counting[key] = nil
        cached[key] = (now, value)
        return value
    }

    /// Drops the kept answers, so the next call counts again.
    public func forget() { cached = [:] }

    private struct Found: Sendable {
        var events: [ActivityStats.Kind: [Date]] = [:]
        var sent: [ActivityStats.SentMessage] = []
        var factoryAnswers: [ActivityStats.FactoryAnswer] = []
    }

    /// What happened since `start` in what `filter` shows, read on the main actor without parsing anything; replies
    /// are checked for questions off it. A session counts where it shows (`SessionHub.shows`), a pull request by its
    /// repository's scope (else by the session that noticed it merge), a factory item and its questions by the item's
    /// scope, a build by its own.
    private func gather(since start: Date, filter: ScopeFilter) -> Found {
        var found = Found()
        func add(_ kind: ActivityStats.Kind, _ date: Date) { found.events[kind, default: []].append(date) }

        let hub = engine.sessions
        hub.loadIfNeeded()
        var mergedSeen = Set<Int>()
        let prs = engine.tracker.pullRequests?.closed.filter(\.completed) ?? []
        let index = engine.index
        for pr in prs {
            guard let at = Self.date(pr.closed), !mergedSeen.contains(pr.id),
                  filter.shows(pr.scope ?? index.scope(ofRepo: pr.repo)) else { continue }
            mergedSeen.insert(pr.id)
            if at >= start { add(.prsMerged, at) }
        }
        for s in hub.list where !s.isEmptyDraft && hub.shows(s, filter) {
            if s.created >= start { add(.sessions, s.created) }
            if let o = s.prOutcome, o.kind == .merged, o.mine, mergedSeen.insert(o.number).inserted, o.at >= start {
                add(.prsMerged, o.at)
            }
            guard s.updated >= start || s.chat.isBusy || s.chat.items.last?.at.map({ $0 >= start }) == true else { continue }
            var lastReply: String?
            for item in s.chat.items {
                switch item.role {
                case .assistant:
                    lastReply = item.text
                case .user:
                    guard ChatSender.isTheUser(item.from), item.from != nil || CrewMessage.split(item.text) == nil else { continue }
                    if let at = item.at, at >= start {
                        add(.messages, at)
                        found.sent.append(.init(session: s.id, at: at, after: lastReply))
                    }
                    lastReply = nil
                default:
                    break
                }
            }
        }

        let factories = engine.factories
        factories.loadIfNeeded()
        for f in factories.list {
            guard let run = f.run else { continue }
            func shows(_ q: FactoryQuestion) -> Bool {
                if let task = run.tasks.first(where: { t in q.workItem.map { $0 == t.workItem } ?? (t.sessionID == q.sessionID) }) {
                    return filter.shows(task.scope)
                }
                return filter.shows(any: f.rules.scopes)
            }
            for t in run.tasks where filter.shows(t.scope) {
                guard let at = t.finished, at >= start,
                      t.doneByUser == true || factories.landing(t)?.waitsToMerge != true else { continue }
                add(.factoryDone, at)
            }
            for q in run.questions where shows(q) {
                guard let at = q.answered, at >= start, q.indirect != true, let a = q.answer, !a.isEmpty else { continue }
                found.factoryAnswers.append(.init(session: q.sessionID, at: at))
            }
        }

        for d in engine.tests.center.deliveries where d.created >= start && d.state != .building && filter.shows(d.scope) {
            add(d.wentWrong ? .buildsFailed : .buildsOk, d.created)
        }
        return found
    }

    /// A pull request's `closed` time (ISO 8601, with or without fractions of a second).
    nonisolated static func date(_ raw: String) -> Date? {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: raw) { return d }
        iso.formatOptions = [.withInternetDateTime]
        return iso.date(from: raw)
    }
}

extension MindWheelEngine {
    func registerStats() {
        methods.register("stats.summary") { [unowned self] _, p in await stats.summary(days: p["days"]?.int, filter: scopeFilter(param: p)) }
        actions.register("stats.summary") { [unowned self] p in
            let data = await stats.summary(days: p["days"]?.int, filter: scopeFilter(param: p))
            let t = data["totals"]
            func n(_ k: ActivityStats.Kind) -> Int { t?[k.rawValue]?.int ?? 0 }
            let days = data["days"]?.array?.count ?? 0
            let speech = "Over the last \(ActionText.count(days, "day")): \(ActionText.count(n(.sessions), "session")) started, "
                + "\(ActionText.count(n(.messages), "message")) sent, \(ActionText.count(n(.questionsAnswered), "question")) answered, "
                + "\(n(.factoryDone)) factory items done, \(ActionText.count(n(.prsMerged), "pull request")) merged, "
                + "\(n(.buildsOk)) builds ok and \(n(.buildsFailed)) failed."
            return ActionResult(speech, data: data)
        }
    }
}

import Foundation
import KBCore

/// `stats.summary`: what happened each day, counted from what the engine keeps (docs/remote-api.md, "Statistics").
/// The answer is kept for `maxAge`, and callers asking while it is counted wait for the same count.
@MainActor
public final class StatsCenter {
    unowned let engine: MindWheelEngine
    public var maxAge: TimeInterval = 60
    public var now: () -> Date = Date.init
    public var calendar = Calendar.current
    private var cached: [Int: (at: Date, value: JSONValue)] = [:]
    private var counting: [Int: Task<JSONValue, Never>] = [:]

    init(engine: MindWheelEngine) {
        self.engine = engine
    }

    public func summary(days raw: Int?) async -> JSONValue {
        let days = ActivityStats.dayCount(raw)
        let now = now()
        if let c = cached[days], now.timeIntervalSince(c.at) < maxAge, now >= c.at { return c.value }
        if let t = counting[days] { return await t.value }
        let found = gather(since: ActivityStats.start(days: days, now: now, calendar: calendar))
        let calendar = calendar
        let task = Task.detached(priority: .utility) { () -> JSONValue in
            var events = found.events
            events[.questionsAnswered] = ActivityStats.answers(found.sent, factory: found.factoryAnswers)
            return ActivityStats.count(events, days: days, now: now, calendar: calendar).json
        }
        counting[days] = task
        let value = await task.value
        counting[days] = nil
        cached[days] = (now, value)
        return value
    }

    /// Drops the kept answers, so the next call counts again.
    public func forget() { cached = [:] }

    private struct Found: Sendable {
        var events: [ActivityStats.Kind: [Date]] = [:]
        var sent: [ActivityStats.SentMessage] = []
        var factoryAnswers: [ActivityStats.FactoryAnswer] = []
    }

    /// What happened since `start`, read on the main actor without parsing anything; replies are checked for
    /// questions off it.
    private func gather(since start: Date) -> Found {
        var found = Found()
        func add(_ kind: ActivityStats.Kind, _ date: Date) { found.events[kind, default: []].append(date) }

        let hub = engine.sessions
        hub.loadIfNeeded()
        var mergedSeen = Set<Int>()
        let prs = engine.tracker.pullRequests?.closed.filter(\.completed) ?? []
        for pr in prs {
            guard let at = Self.date(pr.closed), mergedSeen.insert(pr.id).inserted else { continue }
            if at >= start { add(.prsMerged, at) }
        }
        for s in hub.list where !s.isEmptyDraft {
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
            for t in run.tasks {
                guard let at = t.finished, at >= start,
                      t.doneByUser == true || factories.landing(t)?.waitsToMerge != true else { continue }
                add(.factoryDone, at)
            }
            for q in run.questions {
                guard let at = q.answered, at >= start, q.indirect != true, let a = q.answer, !a.isEmpty else { continue }
                found.factoryAnswers.append(.init(session: q.sessionID, at: at))
            }
        }

        for d in engine.tests.center.deliveries where d.created >= start && d.state != .building {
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
        methods.register("stats.summary") { [unowned self] _, p in await stats.summary(days: p["days"]?.int) }
        actions.register("stats.summary") { [unowned self] p in
            let data = await stats.summary(days: p["days"]?.int)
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

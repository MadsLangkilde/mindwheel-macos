import Foundation

/// What happened each day, for the phones' Statistics charts (`stats.summary` in docs/remote-api.md): counted from
/// what MindWheel keeps, so a day only shows what is still stored about it.
public struct ActivityStats: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case sessions, messages, questionsAnswered, factoryDone, prsMerged, buildsOk, buildsFailed
    }

    public struct Day: Equatable, Sendable {
        /// `YYYY-MM-DD`, in the machine's time zone.
        public var date: String
        public var counts: [Kind: Int]

        public subscript(_ kind: Kind) -> Int { counts[kind] ?? 0 }

        public var json: JSONValue {
            var o: [String: JSONValue] = ["date": .string(date)]
            for k in Kind.allCases { o[k.rawValue] = .number(Double(self[k])) }
            return .object(o)
        }
    }

    public static let defaultDays = 14
    public static let maxDays = 90

    /// Oldest first, today last, every day present.
    public var days: [Day]
    public var generated: Date

    public var totals: [Kind: Int] {
        var t: [Kind: Int] = [:]
        for d in days { for (k, n) in d.counts { t[k, default: 0] += n } }
        return t
    }

    /// The number of days asked for, within 1…`maxDays`.
    public static func dayCount(_ raw: Int?) -> Int { min(maxDays, max(1, raw ?? defaultDays)) }

    /// Where the first of `days` days ending today begins.
    public static func start(days: Int, now: Date, calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: -(days - 1), to: today) ?? today
    }

    /// `events`: when each thing happened, by kind; those outside the days are left out.
    public static func count(_ events: [Kind: [Date]], days: Int, now: Date = Date(), calendar: Calendar = .current) -> ActivityStats {
        let start = start(days: days, now: now, calendar: calendar)
        var list: [Day] = (0..<days).map { i in
            let date = calendar.date(byAdding: .day, value: i, to: start) ?? start
            let c = calendar.dateComponents([.year, .month, .day], from: date)
            return Day(date: String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0), counts: [:])
        }
        for (kind, dates) in events {
            for d in dates where d >= start {
                guard let i = calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: d)).day,
                      list.indices.contains(i) else { continue }
                list[i].counts[kind, default: 0] += 1
            }
        }
        return ActivityStats(days: list, generated: now)
    }

    public var json: JSONValue {
        var t: [String: JSONValue] = [:]
        let sums = totals
        for k in Kind.allCases { t[k.rawValue] = .number(Double(sums[k] ?? 0)) }
        return ["days": .array(days.map(\.json)), "totals": .object(t), "generated": .number(generated.timeIntervalSince1970.rounded())]
    }

    /// One of the user's own messages in a session, with the reply it followed when that reply was the latest
    /// since the user last wrote.
    public struct SentMessage: Sendable {
        public var session: String
        public var at: Date
        public var after: String?

        public init(session: String, at: Date, after: String?) {
            self.session = session
            self.at = at
            self.after = after
        }

        /// It answers a question: the reply before it waited on the user (`OpenQuestion.waitsOnUser`).
        public var answers: Bool { after.map(OpenQuestion.waitsOnUser) ?? false }
    }

    /// A factory question the user answered, by its session.
    public struct FactoryAnswer: Sendable {
        public var session: String
        public var at: Date

        public init(session: String, at: Date) {
            self.session = session
            self.at = at
        }
    }

    /// When the user answered a question: messages that answered a session's question, and factory questions they
    /// answered on the board. Writing in the session also answers the factory's copy of its question, so a factory
    /// answer within `window` of an answer in the same session counts once.
    public static func answers(_ sent: [SentMessage], factory: [FactoryAnswer], window: TimeInterval = 10) -> [Date] {
        let inSessions = sent.filter(\.answers)
        let bySession = Dictionary(grouping: inSessions, by: \.session).mapValues { $0.map(\.at) }
        let onBoard = factory.filter { a in !(bySession[a.session] ?? []).contains { abs($0.timeIntervalSince(a.at)) <= window } }
        return inSessions.map(\.at) + onBoard.map(\.at)
    }
}

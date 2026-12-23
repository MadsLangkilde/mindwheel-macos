import Foundation
import KBCore

/// `sessions.list` items kept between calls. Phones ask for the list again on every `session.changed`, often from
/// several screens at once; an item is worked out again only when its session changed (`stamp`) or after `ttl`,
/// for what it shows from elsewhere (its factory, where its code is, the usage limit).
struct SessionListCache {
    static let ttl: TimeInterval = 3

    private var items: [String: (stamp: Int, at: Date, json: JSONValue)] = [:]

    mutating func item(_ id: String, stamp: Int, now: Date = Date(), make: () -> JSONValue) -> JSONValue {
        if let c = items[id], c.stamp == stamp, now.timeIntervalSince(c.at) < Self.ttl { return c.json }
        let json = make()
        items[id] = (stamp, now, json)
        return json
    }

    mutating func forget(_ id: String) { items[id] = nil }

    mutating func clear() { items = [:] }

    /// What a session's list item depends on of its own, hashed.
    @MainActor
    static func stamp(_ s: WorkSession, archived: Bool) -> Int {
        var h = Hasher()
        h.combine(s.title)
        h.combine(s.updated)
        h.combine(archived)
        h.combine(s.project)
        h.combine(s.space.rawValue)
        h.combine(s.role.rawValue)
        h.combine(s.parentID)
        h.combine(s.chat.itemsRevision)
        h.combine(s.chat.isBusy)
        h.combine(s.chat.isRunning)
        h.combine(s.chat.denials)
        h.combine(s.chat.activity)
        h.combine(s.chat.retryItemID)
        h.combine(s.connectionLostAt)
        h.combine(s.archived)
        h.combine(s.archiveAsk)
        h.combine(s.overviewAsk?.question)
        h.combine(s.trustAsk != nil)
        h.combine(s.trackerAsk?.question)
        h.combine(s.backgroundState.rawValue)
        h.combine(s.backgroundPrompt?.title)
        h.combine(s.backgroundActivity)
        h.combine(s.keeping?.rawValue)
        h.combine(s.foreignFolder)
        h.combine(s.queued.count)
        h.combine(s.questionSettledAt)
        h.combine(s.dismissedQuestions)
        h.combine(s.limitStopped)
        h.combine(s.chat.needsSignIn)
        h.combine(s.prOutcome?.answer?.rawValue)
        h.combine(s.prOutcome?.kind.rawValue)
        h.combine(s.progress?.current)
        h.combine(s.progress?.now)
        h.combine(s.progress?.done)
        h.combine(s.progress?.steps)
        h.combine(s.about)
        return h.finalize()
    }
}

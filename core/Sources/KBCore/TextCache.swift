import Foundation

/// What was worked out from a text, kept for the next time the same text comes by. Holds two generations: when the
/// newer one is full it becomes the older and the oldest is dropped, so what is still in use stays without bookkeeping.
public final class TextCache<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var newer: [String: Value] = [:]
    private var older: [String: Value] = [:]

    public init(limit: Int) {
        self.limit = max(1, limit)
    }

    public func value(_ text: String) -> Value? {
        lock.lock()
        defer { lock.unlock() }
        if let v = newer[text] { return v }
        guard let v = older[text] else { return nil }
        insert(text, v)
        return v
    }

    public func store(_ text: String, _ value: Value) {
        lock.lock()
        defer { lock.unlock() }
        insert(text, value)
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return newer.count + older.count
    }

    private func insert(_ text: String, _ value: Value) {
        if newer.count >= limit {
            older = newer
            newer = [:]
        }
        newer[text] = value
    }
}

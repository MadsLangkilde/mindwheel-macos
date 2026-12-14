import Foundation
import KBCore
import Observation

/// Keeps the knowledge base in step with the user's other Macs (`kb mirror`), when they turned it on: at launch and
/// every ten minutes while MindWheel runs, and when they ask.
@MainActor
@Observable
public final class MirrorCenter {
    public static let autoSyncKey = "mirrorAutoSync"
    static let interval: TimeInterval = 600

    public private(set) var status: KBMirrorStatus?
    public private(set) var syncing = false
    /// What the last sync did, or why it didn't work.
    public private(set) var lastMessage: String?
    public private(set) var lastFailed = false

    @ObservationIgnored unowned let engine: MindWheelEngine
    @ObservationIgnored private var lastAttempt = Date.distantPast

    init(engine: MindWheelEngine) { self.engine = engine }

    public var autoSync: Bool {
        get { engine.platform.defaults.bool(forKey: Self.autoSyncKey) }
        set { engine.platform.defaults.set(newValue, forKey: Self.autoSyncKey) }
    }

    public func refresh() async {
        status = await engine.cli.mirrorStatus()
    }

    /// From the crew tick: a sync when one is due.
    func tick() {
        guard autoSync, !syncing, Date().timeIntervalSince(lastAttempt) > Self.interval else { return }
        Task { await syncNow() }
    }

    public func syncNow() async {
        guard !syncing else { return }
        syncing = true
        lastAttempt = Date()
        defer { syncing = false }
        switch await engine.cli.mirrorSync() {
        case .success(let r):
            lastFailed = false
            lastMessage = r.text
            if r.received > 0 { engine.reload() }
            if !r.conflicts.isEmpty { engine.report(r.text) }
        case .failure(let e):
            lastFailed = true
            lastMessage = e.stderr.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "kb: ", with: "")
        }
        await refresh()
    }

    public func setUp(remote: String, join: Bool) async {
        syncing = true
        defer { syncing = false }
        switch await engine.cli.mirrorSetup(remote: remote, join: join) {
        case .success(let text):
            lastFailed = false
            lastMessage = text
            if join { engine.reload() }
        case .failure(let e):
            lastFailed = true
            lastMessage = e.stderr.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "kb: ", with: "")
        }
        await refresh()
    }
}

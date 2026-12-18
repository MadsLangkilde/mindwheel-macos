import Foundation
import KBCore

/// What a look at the release feed found (`app.update.check`).
public struct AppUpdateCheck: Equatable, Sendable {
    public var running: String?
    /// The newest release for this platform when it is newer than the running one; nil when nothing is.
    public var latest: ReleaseFeed.Release?
    /// This MindWheel can update itself; false with `reason` (a development build, no download it can check for this
    /// platform, a copy that can't replace itself, a version whose signature was refused).
    public var canInstall: Bool
    public var reason: String?

    public init(running: String?, latest: ReleaseFeed.Release?, canInstall: Bool, reason: String? = nil) {
        self.running = running
        self.latest = latest
        self.canInstall = canInstall
        self.reason = canInstall ? nil : reason
    }

    public var available: Bool { latest != nil }
}

public enum AppUpdatePhase: String, Sendable, CaseIterable {
    case downloading, verifying, installing, restarting, failed
}

/// One step of an update (`app.update.progress`).
public struct AppUpdateProgress: Equatable, Sendable {
    public var version: String
    public var phase: AppUpdatePhase
    /// 0…1 while downloading, once the size is known.
    public var fraction: Double?
    public var message: String

    public init(version: String, phase: AppUpdatePhase, fraction: Double? = nil, message: String) {
        self.version = version
        self.phase = phase
        self.fraction = fraction
        self.message = message
    }

    public var json: JSONValue {
        var o: [String: JSONValue] = ["version": .string(version), "phase": .string(phase.rawValue), "message": .string(message)]
        if let fraction { o["fraction"] = .number(min(1, max(0, fraction))) }
        return .object(o)
    }
}

/// Updating MindWheel from the phone (docs/remote-api.md, Updating MindWheel from the phone): the check, one install at
/// a time, and its progress to every connected phone. The work itself is the platform's `AppUpdating`.
@MainActor
public final class AppUpdateCenter {
    public enum State: String, Sendable { case idle, downloading, installing, restarting }

    unowned let engine: MindWheelEngine
    public private(set) var state = State.idle
    /// The version being installed while `state` isn't idle.
    public private(set) var installing: String?
    /// The last step reported while one runs, for a phone that connects in the middle.
    public private(set) var last: AppUpdateProgress?
    private var lastCheck: (at: Date, result: AppUpdateCheck)?
    /// How long a check stands in for a new one when an install is asked for.
    static let checkLifetime: TimeInterval = 300

    init(engine: MindWheelEngine) { self.engine = engine }

    private var updater: AppUpdating {
        get throws {
            guard let u = engine.platform.updater else {
                throw RemoteError.unavailable("MindWheel on this \(engine.platform.machineWord) can't update itself from the phone yet. Update it there.")
            }
            return u
        }
    }

    public func check() async throws -> AppUpdateCheck {
        let u = try updater
        do {
            let found = try await u.checkForUpdate()
            lastCheck = (Date(), found)
            return found
        } catch let e as RemoteError {
            throw e
        } catch {
            throw RemoteError(code: "failed", message: error.localizedDescription)
        }
    }

    public func checkJSON(_ c: AppUpdateCheck) -> JSONValue {
        var o: [String: JSONValue] = [
            "running": c.running.map(JSONValue.string) ?? .null,
            "available": .bool(c.available),
            "latest": c.latest.map { r in
                var l: [String: JSONValue] = ["version": .string(r.version), "notes": .array(r.notes.map(JSONValue.string)), "beta": .bool(r.beta)]
                if let t = r.title { l["title"] = .string(t) }
                return .object(l)
            } ?? .null,
            "canInstall": .bool(c.canInstall),
            "state": .string(state.rawValue),
        ]
        if let reason = c.reason { o["reason"] = .string(reason) }
        if state != .idle, let last { o["progress"] = last.json }
        return .object(o)
    }

    /// Starts installing `version`, which must be the newest the feed offers. A second call while one runs gets the
    /// running one's answer and starts nothing.
    @discardableResult
    public func install(version asked: String) async throws -> String {
        if state != .idle, let installing { return installing }
        let u = try updater
        let wanted = asked.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { throw RemoteError.badParams("Which version? Give the one app.update.check found.") }
        // Taken before the feed is read, so a second call in the meantime doesn't start another.
        state = .downloading
        installing = wanted
        last = nil
        let found: AppUpdateCheck
        do {
            if let c = lastCheck, Date().timeIntervalSince(c.at) < Self.checkLifetime, c.result.latest?.version == wanted {
                found = c.result
            } else {
                found = try await check()
            }
            guard let latest = found.latest else {
                throw RemoteError.badParams("MindWheel \(found.running ?? "") is already the newest version.")
            }
            guard AppVersion(latest.version) == AppVersion(wanted) else {
                throw RemoteError.badParams("MindWheel \(latest.version) is the newest version now, not \(wanted). Check again.")
            }
            guard found.canInstall else {
                throw RemoteError.unavailable(found.reason ?? "This MindWheel can't update itself. Update it on the \(engine.platform.machineWord).")
            }
        } catch {
            state = .idle
            installing = nil
            throw error
        }
        u.installUpdate(version: wanted) { [weak self] p in self?.report(p) }
        return wanted
    }

    /// One step of an update, from a phone's install or one started on the computer itself: to every phone.
    public func report(_ p: AppUpdateProgress) {
        switch p.phase {
        case .downloading: state = .downloading
        case .verifying, .installing: state = .installing
        case .restarting: state = .restarting
        case .failed: state = .idle
        }
        installing = p.phase == .failed ? nil : p.version
        last = p.phase == .failed ? nil : p
        if p.phase == .failed { lastCheck = nil }
        engine.remote.broadcast("app.update.progress", p.json)
    }
}

extension MindWheelEngine {
    func registerUpdateMethods() {
        methods.register("app.update.check") { [unowned self] _, _ in
            appUpdates.checkJSON(try await appUpdates.check())
        }
        methods.register("app.update.install") { [unowned self] _, p in
            let version = try await appUpdates.install(version: p["version"]?.string ?? "")
            return ["started": true, "version": .string(version)]
        }
        actions.register("app.update.check") { [unowned self] _ in
            let c = try await appUpdates.check()
            let text: String
            if let latest = c.latest {
                text = "MindWheel \(latest.version) is out; this one is \(c.running ?? "unknown")."
                    + (c.canInstall ? "" : " " + (c.reason ?? "It can't update itself."))
            } else {
                text = "MindWheel \(c.running ?? "") is the newest version."
            }
            return ActionResult(text, data: appUpdates.checkJSON(c))
        }
        actions.register("app.update.install") { [unowned self] p in
            let version = try await appUpdates.install(version: p["version"]?.string ?? "")
            return ActionResult("Updating MindWheel to \(version). It restarts by itself when it's done.",
                                data: ["started": true, "version": .string(version)])
        }
    }
}

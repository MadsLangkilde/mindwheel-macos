import Foundation
import KBCore
import Testing
@testable import KBEngine

@MainActor
final class FakeUpdater: AppUpdating {
    var running: String? = "1.2.0"
    var newest: ReleaseFeed.Release? = ReleaseFeed.Release(version: "1.3.0", title: "Faster phones", notes: ["Reconnects sooner"])
    var cannot: String?
    var checkFails: String?
    var checks = 0
    var installs: [String] = []
    var report: ((AppUpdateProgress) -> Void)?

    nonisolated var runningVersion: String? { "1.2.0" }

    func checkForUpdate() async throws -> AppUpdateCheck {
        checks += 1
        if let checkFails { throw RemoteError(code: "failed", message: checkFails) }
        return AppUpdateCheck(running: running, latest: newest, canInstall: cannot == nil, reason: cannot)
    }

    func installUpdate(version: String, progress: @escaping @MainActor (AppUpdateProgress) -> Void) {
        installs.append(version)
        report = progress
    }
}

/// Updating MindWheel from the phone: the check, one install at a time, its progress to the phones, and failures.
@MainActor
@Suite(.serialized) struct AppUpdateEngineTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("kb-update-\(UUID().uuidString)")
    let defaults = UserDefaults(suiteName: "kb-update-\(UUID().uuidString)")!

    func makeEngine(updater: FakeUpdater?, transport: FakeTransport = FakeTransport()) throws -> MindWheelEngine {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try #"{"version": 1, "projects": [{"id": "alpha", "title": "Alpha", "paths": []}]}"#
            .write(to: root.appendingPathComponent("kb.json"), atomically: true, encoding: .utf8)
        var platform = EnginePlatform(name: "Windows", machineWord: "PC", secrets: MemorySecretStore(), transport: transport,
                                      defaults: defaults, pluginRoot: { "/nonexistent" })
        platform.updater = updater
        let engine = MindWheelEngine(rootPath: root.path, platform: platform, remoteFolder: root.appendingPathComponent("remote"))
        engine.isolate(in: root.appendingPathComponent("data"))
        engine.reload()
        return engine
    }

    /// A paired phone on the engine's server, to see the events it gets.
    func pairedPhone(_ engine: MindWheelEngine, _ transport: FakeTransport) async throws -> FakeConnection {
        engine.remote.openPairing = true
        engine.remote.start()
        let phone = FakeConnection()
        transport.listener?.onConnection?(phone)
        phone.onText?(#"{"id":"p","method":"pair","params":{"code":"","name":"Pixel"}}"#)
        for _ in 0..<200 where phone.sent.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(phone.sent.first?["result"]?["token"]?.string != nil)
        return phone
    }

    func events(_ phone: FakeConnection) -> [JSONValue] {
        phone.sent.filter { $0["event"]?.string == "app.update.progress" }.compactMap { $0["data"] }
    }

    func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    func client() -> RemoteClient { RemoteClient(FakeConnection()) }

    @Test func checkSaysWhatIsOutAndWhetherItCanInstall() async throws {
        let updater = FakeUpdater()
        let engine = try makeEngine(updater: updater)
        let hello = engine.helloResult()
        #expect(hello["appVersion"]?.string == "1.2.0")
        #expect(hello["features"]?.array?.contains("update") == true)

        let c = try await engine.call("app.update.check", [:], from: client())
        #expect(c["running"]?.string == "1.2.0" && c["available"]?.bool == true && c["canInstall"]?.bool == true)
        #expect(c["latest"]?["version"]?.string == "1.3.0" && c["latest"]?["title"]?.string == "Faster phones")
        #expect(c["latest"]?["notes"]?.array == ["Reconnects sooner"] && c["latest"]?["beta"]?.bool == false)
        #expect(c["state"]?.string == "idle" && c["reason"] == nil)

        updater.newest = nil
        let none = try await engine.call("app.update.check", [:], from: client())
        #expect(none["available"]?.bool == false && none["latest"] == .null)

        updater.newest = ReleaseFeed.Release(version: "1.3.0")
        updater.cannot = "This MindWheel is a development build, so it doesn't update itself."
        let dev = try await engine.call("app.update.check", [:], from: client())
        #expect(dev["canInstall"]?.bool == false && dev["reason"]?.string?.contains("development build") == true)
        await #expect(throws: RemoteError.self) { _ = try await engine.call("app.update.install", ["version": "1.3.0"], from: client()) }
        #expect(updater.installs.isEmpty)

        updater.checkFails = "The update server can't be reached."
        do {
            _ = try await engine.call("app.update.check", [:], from: client())
            Issue.record("a failed check throws")
        } catch let e as RemoteError {
            #expect(e.code == "failed" && e.message == "The update server can't be reached.")
        }
    }

    @Test func withoutAnUpdaterTheHostSaysItCant() async throws {
        let engine = try makeEngine(updater: nil)
        #expect(engine.helloResult()["features"]?.array?.contains("update") == false)
        #expect(engine.helloResult()["appVersion"] == .null)
        do {
            _ = try await engine.call("app.update.check", [:], from: client())
            Issue.record("unavailable without an updater")
        } catch let e as RemoteError {
            #expect(e.code == "unavailable")
        }
    }

    @Test func installReportsProgressToThePhonesAndRunsOnce() async throws {
        let transport = FakeTransport()
        let updater = FakeUpdater()
        let engine = try makeEngine(updater: updater, transport: transport)
        let phone = try await pairedPhone(engine, transport)

        await #expect(throws: RemoteError.self) { _ = try await engine.call("app.update.install", ["version": "1.4.0"], from: client()) }
        #expect(engine.appUpdates.state == .idle && updater.installs.isEmpty)

        let started = try await engine.call("app.update.install", ["version": "1.3.0"], from: client())
        #expect(started["started"]?.bool == true && started["version"]?.string == "1.3.0")
        #expect(updater.installs == ["1.3.0"])
        let again = try await engine.call("app.update.install", ["version": "1.3.0"], from: client())
        #expect(again["started"]?.bool == true && again["version"]?.string == "1.3.0")
        #expect(updater.installs == ["1.3.0"], "a second call starts nothing")

        let report = try #require(updater.report)
        report(AppUpdateProgress(version: "1.3.0", phase: .downloading, fraction: 0.4, message: "Downloading MindWheel 1.3.0…"))
        #expect(engine.appUpdates.state == .downloading)
        let mid = try await engine.call("app.update.check", [:], from: client())
        #expect(mid["state"]?.string == "downloading" && mid["progress"]?["fraction"]?.double == 0.4)
        report(AppUpdateProgress(version: "1.3.0", phase: .verifying, message: "Checking…"))
        report(AppUpdateProgress(version: "1.3.0", phase: .installing, message: "Installing…"))
        report(AppUpdateProgress(version: "1.3.0", phase: .restarting, message: "Restarting…"))
        #expect(engine.appUpdates.state == .restarting)
        await waitUntil { events(phone).count == 4 }
        let seen = events(phone)
        #expect(seen.map { $0["phase"]?.string } == ["downloading", "verifying", "installing", "restarting"])
        #expect(seen.first?["fraction"]?.double == 0.4 && seen.first?["version"]?.string == "1.3.0")
        #expect(seen.last?["fraction"] == nil && seen.last?["message"]?.string == "Restarting…")
    }

    @Test func aFailureSaysWhyAndAllowsAnotherTry() async throws {
        let transport = FakeTransport()
        let updater = FakeUpdater()
        let engine = try makeEngine(updater: updater, transport: transport)
        let phone = try await pairedPhone(engine, transport)

        _ = try await engine.call("app.update.install", ["version": "1.3.0"], from: client())
        updater.report?(AppUpdateProgress(version: "1.3.0", phase: .failed, message: "The new version's signature doesn't check out, so it wasn't installed."))
        #expect(engine.appUpdates.state == .idle && engine.appUpdates.installing == nil)
        await waitUntil { !events(phone).isEmpty }
        #expect(events(phone).last?["phase"]?.string == "failed")
        #expect(events(phone).last?["message"]?.string?.contains("signature") == true)
        let checksBefore = updater.checks

        _ = try await engine.call("app.update.install", ["version": "1.3.0"], from: client())
        #expect(updater.installs == ["1.3.0", "1.3.0"])
        #expect(updater.checks == checksBefore + 1, "after a failure the feed is read again")
    }

    @Test func theActionAsksFirstAndTheCheckActionSpeaks() async throws {
        let updater = FakeUpdater()
        let engine = try makeEngine(updater: updater)
        let check = await engine.actions.run("app.update.check", [:], channel: .remote)
        guard case .done(let r) = check else { Issue.record("check runs"); return }
        #expect(r.speech.contains("1.3.0") && r.data["available"]?.bool == true)
        let install = await engine.actions.run("app.update.install", ["version": "1.3.0"], channel: .model)
        guard case .confirm(let token, let question) = install else { Issue.record("install asks first"); return }
        #expect(question.contains("1.3.0"))
        #expect(updater.installs.isEmpty)
        _ = await engine.actions.confirm(token, channel: .model)
        #expect(updater.installs == ["1.3.0"])
    }
}

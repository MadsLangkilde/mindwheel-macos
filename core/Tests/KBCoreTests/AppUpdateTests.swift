import Foundation
import Testing
@testable import KBCore

@Suite struct AppUpdateTests {
    @Test func onlyAnAppInAWritableFolderReplacesItself() {
        #expect(AppUpdate.cannotReplace(appPath: "/Applications/MindWheel.app", folderWritable: true) == nil)
        #expect(AppUpdate.cannotReplace(appPath: "/Volumes/MindWheel/MindWheel.app", folderWritable: true) != nil)
        #expect(AppUpdate.cannotReplace(appPath: "/private/var/folders/x/AppTranslocation/ABC/d/MindWheel.app", folderWritable: true) != nil)
        #expect(AppUpdate.cannotReplace(appPath: "/Applications/MindWheel.app", folderWritable: false) != nil)
    }

    @Test func theNewAppMustBeMindWheelAtTheOfferedVersion() {
        let good: [String: Any] = ["CFBundleIdentifier": "dk.langkilde.kb", "CFBundleShortVersionString": "0.3.0"]
        #expect(AppUpdate.problem(info: good, bundleID: "dk.langkilde.kb", version: "0.3.0") == nil)
        #expect(AppUpdate.problem(info: good, bundleID: "other.app", version: "0.3.0") != nil)
        #expect(AppUpdate.problem(info: good, bundleID: "dk.langkilde.kb", version: "0.4.0")?.contains("0.3.0") == true)
    }

    @Test func stagedAndBackupSitBesideTheApp() {
        let app = URL(fileURLWithPath: "/Users/x/Applications/MindWheel.app")
        #expect(AppUpdate.stagedURL(for: app).path == "/Users/x/Applications/.MindWheel-update.app")
        #expect(AppUpdate.backupURL(for: app).path == "/Users/x/Applications/.MindWheel-previous.app")
    }

    #if os(macOS)
    @Test func theScriptSwapsTheAppsOnceTheOldOneHasQuitThenOpensIt() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("appupdate-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = dir.appendingPathComponent("MindWheel.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try "old".write(to: app.appendingPathComponent("v"), atomically: true, encoding: .utf8)
        let staged = AppUpdate.stagedURL(for: app)
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
        try "new".write(to: staged.appendingPathComponent("v"), atomically: true, encoding: .utf8)
        let opened = dir.appendingPathComponent("opened")

        let running = Process()
        running.executableURL = URL(fileURLWithPath: "/bin/sleep")
        running.arguments = ["0.5"]
        try running.run()
        let swap = Process()
        swap.executableURL = URL(fileURLWithPath: "/bin/sh")
        swap.arguments = AppUpdate.swapArguments(pid: running.processIdentifier, current: app,
                                                 open: ["/usr/bin/touch", opened.path])
        try swap.run()
        // Still waiting while the old app runs.
        Thread.sleep(forTimeInterval: 0.2)
        #expect(try String(contentsOf: app.appendingPathComponent("v"), encoding: .utf8) == "old")
        running.waitUntilExit()
        swap.waitUntilExit()
        #expect(swap.terminationStatus == 0)
        #expect(try String(contentsOf: app.appendingPathComponent("v"), encoding: .utf8) == "new")
        #expect(!FileManager.default.fileExists(atPath: staged.path))
        #expect(!FileManager.default.fileExists(atPath: AppUpdate.backupURL(for: app).path))
        #expect(FileManager.default.fileExists(atPath: opened.path))
    }

    @Test func withoutAStagedAppTheOldOneStaysAndStillOpens() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("appupdate-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = dir.appendingPathComponent("MindWheel.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let opened = dir.appendingPathComponent("opened")
        let swap = Process()
        swap.executableURL = URL(fileURLWithPath: "/bin/sh")
        swap.arguments = AppUpdate.swapArguments(pid: 999_999, current: app, open: ["/usr/bin/touch", opened.path])
        try swap.run()
        swap.waitUntilExit()
        #expect(FileManager.default.fileExists(atPath: app.path))
        #expect(FileManager.default.fileExists(atPath: opened.path))
    }
    #endif
}

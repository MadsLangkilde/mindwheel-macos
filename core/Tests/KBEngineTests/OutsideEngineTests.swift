import Foundation
import KBCore
import Testing
@testable import KBEngine

/// Sessions started in a terminal or Claude desktop in a project's folder: found, carried on, left alone.
@MainActor
@Suite struct OutsideEngineTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("kb-outside-\(UUID().uuidString)")
    let defaults = UserDefaults(suiteName: "kb-outside-\(UUID().uuidString)")!

    func write(_ path: String, _ text: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    var repo: String { root.appendingPathComponent("repo").path }

    func makeEngine() throws -> MindWheelEngine {
        try FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
        try write("kb.json", #"{"version": 1, "projects": [{"id": "alpha", "title": "Alpha", "paths": ["\#(repo)"]}]}"#)
        let platform = EnginePlatform(name: "Windows", machineWord: "PC", secrets: MemorySecretStore(), transport: FakeTransport(),
                                      defaults: defaults, pluginRoot: { "/nonexistent" })
        let engine = MindWheelEngine(rootPath: root.path, platform: platform, remoteFolder: root.appendingPathComponent("remote"))
        engine.isolate(in: root.appendingPathComponent("data"))
        engine.reload()
        engine.sessions.claudeProjects = root.appendingPathComponent("claude-projects")
        // The tests' repositories are in the temporary folder, which is never offered otherwise.
        engine.sessions.toolingFolders.temporary = []
        return engine
    }

    func transcript() -> String {
        [
            #"{"type":"user","sessionId":"t1","cwd":"\#(repo)","entrypoint":"cli","timestamp":"2026-12-16T08:00:00.000Z","message":{"role":"user","content":"Fix the build"}}"#,
            #"{"type":"assistant","sessionId":"t1","message":{"content":[{"type":"text","text":"Fixed."}]}}"#,
        ].joined(separator: "\n") + "\n"
    }

    func waitForScan(_ hub: SessionHub) async {
        hub.outsideChecked = .distantPast
        hub.lookForOutsideSessions()
        for _ in 0..<200 where hub.outsideChecking { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func aTerminalSessionIsFoundCarriedOnAndItsTranscriptKept() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let folder = OutsideSessions.encode(repo)
        try write("claude-projects/\(folder)/t1.jsonl", transcript())
        await waitForScan(hub)
        let found = try #require(hub.outside.first)
        #expect(hub.outside.count == 1 && found.title == "Fix the build" && found.origin == .terminal && found.project == "alpha")

        let s = hub.continueOutside(found, show: false)
        #expect(s.claudeSessionID == "t1" && s.startedIn == .terminal && s.project == "alpha" && s.space == .build)
        #expect(s.workingDirectory.path == repo)
        #expect(s.chat.items.map(\.text) == ["Fix the build", "Fixed."])
        #expect(hub.outside.isEmpty)
        // Carrying it on twice gives the same session.
        #expect(hub.continueOutside(found, show: false) === s)
        await waitForScan(hub)
        #expect(hub.outside.isEmpty)

        // Deleting it in MindWheel leaves the user's transcript alone.
        hub.delete(s)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("claude-projects/\(folder)/t1.jsonl").path))
    }

    @Test func anIgnoredSessionIsListedApartAndComesBack() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        try write("claude-projects/\(OutsideSessions.encode(repo))/t1.jsonl", transcript())
        await waitForScan(hub)
        #expect(hub.outside.count == 1)
        hub.ignoreOutside("t1")
        #expect(hub.outside.isEmpty && hub.outsideHidden.map(\.id) == ["t1"])
        await waitForScan(hub)
        #expect(hub.outside.isEmpty && hub.outsideHidden.map(\.id) == ["t1"])
        hub.showOutsideAgain("t1")
        #expect(hub.outside.map(\.id) == ["t1"] && hub.outsideHidden.isEmpty)
        // A source turned off shows nothing from it.
        hub.setOutsideSource(.terminal, shown: false)
        for _ in 0..<200 where hub.outsideChecking { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(hub.outside.isEmpty)
    }

    @Test func workingTogetherFollowsWhatIsSaidOutsideButNotMindWheelsOwnTurns() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let folder = OutsideSessions.encode(repo)
        try write("claude-projects/\(folder)/t1.jsonl", transcript())
        await waitForScan(hub)
        let s = hub.continueOutside(try #require(hub.outside.first), carry: .together, show: false)
        #expect(s.carry == .together && s.sharesTranscript && s.chat.items.count == 2)
        let file = root.appendingPathComponent("claude-projects/\(folder)/t1.jsonl")
        let h = try FileHandle(forWritingTo: file)
        h.seekToEndOfFile()
        h.write(Data((#"{"type":"user","entrypoint":"sdk-cli","message":{"role":"user","content":"Said in MindWheel"}}"# + "\n"
                      + #"{"type":"user","entrypoint":"cli","message":{"role":"user","content":"Said in the terminal"}}"# + "\n").utf8))
        try h.close()
        hub.followShared(now: Date().addingTimeInterval(10))
        #expect(s.chat.items.map(\.text) == ["Fix the build", "Fixed.", "Said in the terminal"])
        #expect(s.chat.items.last?.from == ChatSender.outside("Terminal"))
        #expect(s.sharedStale)
        // Saved and loaded again, it doesn't read it twice.
        #expect(s.record.transcriptRead == s.transcriptRead)
    }

    @Test func aMindWheelSessionOpenedInTheTerminalIsSharedFromThen() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let folder = OutsideSessions.encode(repo)
        try write("claude-projects/\(folder)/m1.jsonl", #"{"type":"user","entrypoint":"sdk-cli","message":{"role":"user","content":"Earlier"}}"# + "\n")
        let s = hub.newSession(title: "Mine", project: nil, show: false, space: .build, workingDirectory: URL(fileURLWithPath: repo))
        s.claudeSessionID = "m1"
        hub.shareOutside(s, in: .terminal)
        #expect(s.carry == .together && s.startedIn == .terminal && s.sharesTranscript)
        let before = s.chat.items.count
        let h = try FileHandle(forWritingTo: root.appendingPathComponent("claude-projects/\(folder)/m1.jsonl"))
        h.seekToEndOfFile()
        h.write(Data((#"{"type":"user","entrypoint":"cli","message":{"role":"user","content":"From the terminal"}}"# + "\n").utf8))
        try h.close()
        hub.followShared(now: Date().addingTimeInterval(10))
        #expect(s.chat.items.count == before + 1)
        #expect(s.chat.items.last?.text == "From the terminal" && s.chat.items.last?.from == ChatSender.outside("Terminal"))
    }

    @Test func takingOverForksAndLeavesTheOriginal() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        try write("claude-projects/\(OutsideSessions.encode(repo))/t1.jsonl", transcript())
        await waitForScan(hub)
        let s = hub.continueOutside(try #require(hub.outside.first), carry: .takeOver, show: false)
        #expect(s.carry == .takeOver && s.outsideID == "t1" && s.claudeSessionID == "t1")
        // Until its first message gives it an id of its own, it shares the original and never deletes it.
        #expect(s.sharesTranscript)
        s.claudeSessionID = "fork-1"
        #expect(!s.sharesTranscript)
        await waitForScan(hub)
        #expect(hub.outside.isEmpty && hub.outsideHidden.isEmpty)
    }

    @Test func aSessionWorkingInAnotherRepositoryOffersToAddIt() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        hub.folderIntentJudge = { _, _ in true }
        let other = FileManager.default.temporaryDirectory.appendingPathComponent("kb-other-\(UUID().uuidString)/other-app")
        defer { try? FileManager.default.removeItem(at: other.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: other.appendingPathComponent(".git"), withIntermediateDirectories: true)
        let s = hub.newSession(title: "Work", project: "alpha", show: false, space: .build)
        s.chat.items.append(.init(role: .user, text: "Work on it there"))
        hub.noteFolders([other.appendingPathComponent("src/a.swift").path], in: s)
        #expect(s.foreignFolder == other.path)
        try await hub.answerFolder(in: s, add: true)
        #expect(s.foreignFolder == nil)
        let added = try #require(engine.index.projects.first { $0.paths.contains { KBConfig.expandTilde($0) == other.path } })
        #expect(added.title == "Other-app")
        // Known now: not offered again.
        let t = hub.newSession(title: "More", project: "alpha", show: false, space: .build)
        t.chat.items.append(.init(role: .user, text: "Work on it there"))
        hub.noteFolders([other.path], in: t)
        #expect(t.foreignFolder == nil)
    }

    @Test func aRepositoryIsOfferedOnlyOnceTheUserAsksForWorkThere() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        var wanted = false
        var asked: [String] = []
        hub.folderIntentJudge = { _, said in asked = said; return wanted }
        let other = FileManager.default.temporaryDirectory.appendingPathComponent("kb-other-\(UUID().uuidString)/harbor")
        defer { try? FileManager.default.removeItem(at: other.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: other.appendingPathComponent(".git"), withIntermediateDirectories: true)
        let s = hub.newSession(title: "Look", project: "alpha", show: false, space: .build)
        hub.noteFolders([other.path], in: s)
        #expect(s.foreignFolder == nil && asked.isEmpty)
        s.chat.items.append(.init(role: .user, text: "What does Harbor log on start?"))
        hub.checkFolderIntent(s)
        #expect(s.foreignFolder == nil && asked == ["What does Harbor log on start?"])
        hub.checkFolderIntent(s)
        #expect(asked.count == 1)
        s.chat.items.append(.init(role: .user, text: "From another session", from: "session:x"))
        wanted = true
        hub.checkFolderIntent(s)
        #expect(s.foreignFolder == nil)
        s.chat.items.append(.init(role: .user, text: "Fix the logging in Harbor"))
        hub.checkFolderIntent(s)
        #expect(s.foreignFolder == other.path)
    }

    @Test func readingInAnotherRepositoryDoesNotAskButWorkingThereDoes() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        hub.folderIntentJudge = { _, _ in true }
        let other = FileManager.default.temporaryDirectory.appendingPathComponent("kb-other-\(UUID().uuidString)/shop-sdk")
        defer { try? FileManager.default.removeItem(at: other.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: other.appendingPathComponent(".git"), withIntermediateDirectories: true)
        func toolUse(_ name: String, _ input: [String: String]) throws -> String {
            let block: [String: Any] = ["type": "tool_use", "name": name, "input": input]
            let line: [String: Any] = ["type": "assistant", "message": ["content": [block]]]
            return String(decoding: try JSONSerialization.data(withJSONObject: line), as: UTF8.self)
        }
        func run(_ lines: [String], in s: WorkSession) {
            for line in lines {
                for case .toolPaths(let paths) in ClaudeStreamLine.parse(line) { hub.noteFolders(paths, in: s) }
            }
        }
        let s = hub.newSession(title: "Question", project: "alpha", show: false, space: .build)
        s.chat.items.append(.init(role: .user, text: "Work on it there"))
        run([
            try toolUse("Read", ["file_path": other.appendingPathComponent("Sources/Login.swift").path]),
            try toolUse("Grep", ["pattern": "signIn", "path": other.path]),
            try toolUse("Glob", ["pattern": "**/*.swift", "path": other.path]),
            try toolUse("Bash", ["command": "cd \(other.path) && grep -rn signIn Sources | head"]),
            try toolUse("Bash", ["command": "cat \(other.path)/Package.swift"]),
        ], in: s)
        #expect(s.foreignFolder == nil)
        run([try toolUse("Edit", ["file_path": other.appendingPathComponent("Sources/Login.swift").path])], in: s)
        #expect(s.foreignFolder == other.path)
        let t = hub.newSession(title: "Build", project: "alpha", show: false, space: .build)
        t.chat.items.append(.init(role: .user, text: "Work on it there"))
        run([try toolUse("Bash", ["command": "cd \(other.path) && git status"])], in: t)
        #expect(t.foreignFolder == other.path)
    }

    @Test func dependencyCheckoutsAreNeverOffered() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kb-derived-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let checkout = root.appendingPathComponent("DerivedData/ShopApp-abcdefghijklmnop/SourcePackages/checkouts/shop-sdk-ios")
        let module = root.appendingPathComponent("shop-web/node_modules/left-pad")
        for dir in [checkout, module] {
            try FileManager.default.createDirectory(at: dir.appendingPathComponent(".git"), withIntermediateDirectories: true)
        }
        let s = hub.newSession(title: "Work", project: "alpha", show: false, space: .build)
        hub.noteFolders([checkout.appendingPathComponent("Sources/Login.swift").path, module.appendingPathComponent("index.js").path], in: s)
        #expect(s.foreignFolder == nil)
        // The temporary folder itself is never offered either.
        hub.toolingFolders = .standard
        let other = root.appendingPathComponent("plain-repo")
        try FileManager.default.createDirectory(at: other.appendingPathComponent(".git"), withIntermediateDirectories: true)
        let t = hub.newSession(title: "More", project: "alpha", show: false, space: .build)
        hub.noteFolders([other.path], in: t)
        #expect(t.foreignFolder == nil)
    }

    @Test func neverForAFolderIsRemembered() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let other = FileManager.default.temporaryDirectory.appendingPathComponent("kb-other-\(UUID().uuidString)/other-app")
        defer { try? FileManager.default.removeItem(at: other.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: other.appendingPathComponent(".git"), withIntermediateDirectories: true)
        let s = hub.newSession(title: "Work", project: "alpha", show: false, space: .build)
        hub.noteFolders([other.path], in: s)
        try await hub.answerFolder(in: s, add: false, never: true)
        let t = hub.newSession(title: "More", project: "alpha", show: false, space: .build)
        hub.noteFolders([other.path], in: t)
        #expect(t.foreignFolder == nil)
    }

    @Test func worktreesAndCopiesOfARepositoryAskOnceAndANeverCoversThemAll() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        hub.folderIntentJudge = { _, _ in true }
        let (folder, app) = try ForeignFoldersGit.makeRepo()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appendingPathComponent("app-118")
        let second = folder.appendingPathComponent("app-119")
        try ForeignFoldersGit.git(app, "worktree", "add", "-q", "-b", "one", first.path)
        try ForeignFoldersGit.git(app, "worktree", "add", "-q", "-b", "two", second.path)
        // A worktree is offered as its main checkout, once per session for all its copies.
        let s = hub.newSession(title: "Work", project: "alpha", show: false, space: .build)
        s.chat.items.append(.init(role: .user, text: "Work on it there"))
        hub.noteFolders([first.appendingPathComponent("a.txt").path], in: s)
        #expect(s.foreignFolder == ForeignFolders.real(app.path))
        try await hub.answerFolder(in: s, add: false)
        hub.noteFolders([second.path, app.path], in: s)
        #expect(s.foreignFolder == nil)
        // Never covers every worktree of it, in every session.
        let t = hub.newSession(title: "More", project: "alpha", show: false, space: .build)
        t.chat.items.append(.init(role: .user, text: "Work on it there"))
        hub.noteFolders([second.path], in: t)
        #expect(t.foreignFolder == ForeignFolders.real(app.path))
        try await hub.answerFolder(in: t, add: false, never: true)
        let u = hub.newSession(title: "Again", project: "alpha", show: false, space: .build)
        u.chat.items.append(.init(role: .user, text: "Work on it there"))
        hub.noteFolders([first.path, second.path, app.path], in: u)
        #expect(u.foreignFolder == nil)
    }

    @Test func worktreesOfAProjectAreNeverOffered() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        try ForeignFoldersGit.git(URL(fileURLWithPath: repo), "init", "-q")
        try "x".write(toFile: repo + "/a.txt", atomically: true, encoding: .utf8)
        try ForeignFoldersGit.git(URL(fileURLWithPath: repo), "add", ".")
        try ForeignFoldersGit.git(URL(fileURLWithPath: repo), "commit", "-q", "-m", "one")
        let numbered = root.appendingPathComponent("repo-42")
        let claude = root.appendingPathComponent("repo/.claude/worktrees/fix")
        let away = root.appendingPathComponent("trees/feature")
        for (i, wt) in [numbered, claude, away].enumerated() {
            try ForeignFoldersGit.git(URL(fileURLWithPath: repo), "worktree", "add", "-q", "-b", "b\(i)", wt.path)
        }
        let s = hub.newSession(title: "Work", project: "alpha", show: false, space: .build)
        hub.noteFolders([numbered.path, claude.appendingPathComponent("a.txt").path, away.path], in: s)
        #expect(s.foreignFolder == nil)
    }

    @Test func phonesListReadIgnoreAndCarryOnOutsideSessions() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        try write("claude-projects/\(OutsideSessions.encode(repo))/t1.jsonl", transcript())
        await waitForScan(hub)
        func done(_ name: String, _ params: JSONValue) async throws -> ActionResult {
            switch await engine.actions.run(name, params, channel: .ui) {
            case .done(let r): return r
            case .confirm(_, let q): throw ActionError("confirm: \(q)")
            case .failed(let m): throw ActionError(m)
            }
        }
        let list = try await done("outside.list", [:])
        #expect(list.data["sessions"]?.array?.first?["origin"]?.string == "terminal")
        let got = try await done("outside.get", ["id": "t1"])
        #expect(got.data["items"]?.array?.compactMap { $0["text"]?.string } == ["Fix the build", "Fixed."])
        _ = try await done("outside.ignore", ["id": "t1"])
        #expect(hub.outsideHidden.map(\.id) == ["t1"])
        _ = try await done("outside.ignore", ["id": "t1", "ignored": false])
        let carried = try await done("outside.continue", ["id": "t1", "carry": "takeOver"])
        let s = try #require(hub.session(carried.data["session"]?.string))
        #expect(s.carry == .takeOver)
        #expect(engine.sessionJSON(s)["carry"]?.string == "takeOver")
    }
}

/// Temporary git repositories for the folder tests; never the user's.
enum ForeignFoldersGit {
    static func git(_ dir: URL, _ args: String...) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["git", "-C", dir.path, "-c", "user.name=Test", "-c", "user.email=test@example.com"] + args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0, "git \(args.joined(separator: " "))")
    }

    static func makeRepo() throws -> (root: URL, app: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kb-foreign-\(UUID().uuidString)")
        let app = root.appendingPathComponent("app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try git(app, "init", "-q")
        try "x".write(to: app.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try git(app, "add", ".")
        try git(app, "commit", "-q", "-m", "one")
        return (root, app)
    }
}

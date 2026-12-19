import Foundation
import Testing
@testable import KBCore

@Suite struct ForeignFoldersTests {
    @Test func toolCallsNameTheirFoldersAndFiles() {
        #expect(ForeignFolders.paths(tool: "Edit", input: ["file_path": "/work/other/src/a.swift"]) == ["/work/other/src/a.swift"])
        #expect(ForeignFolders.paths(tool: "Grep", input: ["pattern": "x", "path": "/work/other"]) == ["/work/other"])
        #expect(ForeignFolders.paths(tool: "Read", input: ["file_path": "relative.txt"]).isEmpty)
        #expect(ForeignFolders.paths(tool: "Bash", input: ["command": "cd /work/other && git status; git -C ~/x log"]) == ["/work/other", "~/x"])
    }

    @Test func readingIsNotWorking() {
        for tool in ["Read", "Grep", "Glob", "LS"] {
            #expect(ForeignFolders.workPaths(tool: tool, input: ["file_path": "/work/other/a.swift", "path": "/work/other"]).isEmpty)
        }
        #expect(ForeignFolders.workPaths(tool: "Edit", input: ["file_path": "/work/other/a.swift"]) == ["/work/other/a.swift"])
        #expect(ForeignFolders.workPaths(tool: "Write", input: ["file_path": "/work/other/b.swift"]) == ["/work/other/b.swift"])
        let reading = [
            "cd /work/other && grep -rn \"login|signIn\" Sources | head -20",
            "cat /work/other/Package.swift",
            "ls -la /work/other 2>/dev/null; find /work/other -name '*.swift' | wc -l",
            "cd /work/other && sed -n 1,40p README.md 2>&1",
            "cd /work/other",
        ]
        for command in reading {
            #expect(ForeignFolders.isReadOnly(command), "\(command)")
            #expect(ForeignFolders.workPaths(tool: "Bash", input: ["command": command]).isEmpty, "\(command)")
        }
        #expect(ForeignFolders.workPaths(tool: "Bash", input: ["command": "cd /work/other && git status"]) == ["/work/other"])
        #expect(ForeignFolders.workPaths(tool: "Bash", input: ["command": "git -C /work/other log -1"]) == ["/work/other"])
        #expect(ForeignFolders.workPaths(tool: "Bash", input: ["command": "cd /work/other && swift build"]) == ["/work/other"])
        #expect(ForeignFolders.workPaths(tool: "Bash", input: ["command": "echo x > /work/other/notes.txt"]) == ["/work/other/notes.txt"])
        #expect(!ForeignFolders.isReadOnly("sed -i '' s/a/b/ /work/other/a.swift"))
        #expect(!ForeignFolders.isReadOnly("find /work/other -name '*.orig' -delete"))
        #expect(!ForeignFolders.isReadOnly("cd /work/other && xcodebuild -scheme ShopApp build"))
    }

    @Test func dependencyBuildAndCacheFoldersAreNeverProjects() {
        let rules = ForeignFolders.Tooling(home: "/Users/someone")
        let never = [
            // The exact shape of a Swift package Xcode checked out for a project.
            "/Users/someone/Library/Developer/Xcode/DerivedData/ShopApp-abcdefghijklmnopqrstuvwxyzab/SourcePackages/checkouts/shop-sdk-ios",
            "/Users/someone/Library/Developer/Xcode/DerivedData/ShopApp-abcdefghijklmnopqrstuvwxyzab/SourcePackages/checkouts/shop-sdk-ios/Sources/Login.swift",
            "/Users/someone/Library/Caches/org.example.tool/repo",
            "/Users/someone/Library/Application Support/Tool/repo",
            "/tmp/build-1/repo", "/private/var/folders/ab/xyz/T/repo", "/var/folders/ab/xyz/T/repo",
            "/Users/someone/projects/shop-web/node_modules/left-pad",
            "/Users/someone/projects/shop-kit/.build/checkouts/swift-log",
            "/Users/someone/projects/shop-kit/.build/debug",
            "/Users/someone/projects/shop-app/build/SourcePackages/checkouts/shop-sdk-ios",
            "/Users/someone/projects/shop-app/Pods/Alamofire",
            "/Users/someone/projects/shop-app/Carthage/Checkouts/Lottie",
            "/Users/someone/projects/shop-app/DerivedData/ShopApp-abc/Build",
            "/Users/someone/.gradle/caches/modules-2/files-2.1/lib", "/Users/someone/.m2/repository/org/lib",
            "/Users/someone/.cargo/registry/src/index/serde-1.0", "/Users/someone/go/pkg/mod/example.com/lib@v1",
            "/Users/someone/projects/tool/.venv/lib/python3.12/site-packages/requests",
            "/Users/someone/projects/tool/venv/bin", "/opt/python/lib/python3.12/site-packages/requests",
            "/Users/someone/.cache/pre-commit/repo", "/Users/someone/.npm/_cacache", "/Users/someone/.pub-cache/hosted/lib",
        ]
        for p in never { #expect(rules.contains(p), "\(p)") }
        let fine = [
            "/Users/someone/projects/shop-app", "/Users/someone/projects/venv-tools", "/Users/someone/projects/node_modules_guide",
            "/Users/someone/Library/CloudStorage/OneDrive-Shop/repos/shop-app",
            "/Users/someone/Library/Mobile Documents/com~apple~CloudDocs/shop-app", "/work/shop-app",
        ]
        for p in fine { #expect(!rules.contains(p), "\(p)") }
        #expect(!ForeignFolders.Tooling(home: "/Users/someone", temporary: []).contains("/tmp/build-1/repo"))
    }

    @Test func derivedDataBelongsToTheProjectItWasBuiltFrom() throws {
        let (root, app) = try Self.makeRepo()
        defer { try? FileManager.default.removeItem(at: root) }
        let derived = root.appendingPathComponent("DerivedData/ShopApp-abcdefghijklmnopqrstuvwxyzab")
        let checkout = derived.appendingPathComponent("SourcePackages/checkouts/shop-sdk-ios")
        try FileManager.default.createDirectory(at: checkout.appendingPathComponent(".git"), withIntermediateDirectories: true)
        let plist: [String: Any] = ["WorkspacePath": app.appendingPathComponent("ShopApp/ShopApp.xcodeproj").path]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: derived.appendingPathComponent("info.plist"))
        #expect(ForeignFolders.xcodeSource(of: checkout.path) == app.appendingPathComponent("ShopApp/ShopApp.xcodeproj").path)
        let found = try #require(ForeignFolders.repository(of: checkout.appendingPathComponent("Sources/Login.swift").path))
        #expect(found == ForeignFolders.standard(checkout.path))
        #expect(ForeignFolders.mainRepository(of: found) == ForeignFolders.real(app.path))
        #expect(!ForeignFolders.isNew(found, projectPaths: [app.path], sessionFolder: "/elsewhere", kbRoot: "/kb", declined: []))
        #expect(ForeignFolders.xcodeSource(of: app.path) == nil)
    }

    @Test func aFolderIsNamedShortlyWithItsParent() {
        let p = "/Users/someone/Library/Developer/Xcode/DerivedData/ShopApp-abc/SourcePackages/checkouts/shop-sdk-ios"
        #expect(ForeignFolders.shortName(p, home: "/Users/someone") == ("shop-sdk-ios", "…/checkouts"))
        #expect(ForeignFolders.shortName("/Users/someone/projects/shop-app", home: "/Users/someone") == ("shop-app", "~/projects"))
        #expect(ForeignFolders.shortName("/work/shop-app", home: "/Users/someone") == ("shop-app", "/work"))
    }

    @Test func theRepositoryIsTheNearestFolderWithGit() {
        let gits: Set<String> = ["/work/other/.git"]
        #expect(ForeignFolders.repository(of: "/work/other/src/a.swift", exists: { gits.contains($0) }) == "/work/other")
        #expect(ForeignFolders.repository(of: "/tmp/loose/file", exists: { gits.contains($0) }) == nil)
    }

    @Test func onlyRepositoriesOutsideEveryProjectAreNew() {
        let known = ["/work/app", "~/kb-like"]
        #expect(ForeignFolders.isNew("/work/other", projectPaths: known, sessionFolder: "/work/app", kbRoot: "/kb", declined: []))
        #expect(!ForeignFolders.isNew("/work/app", projectPaths: known, sessionFolder: "/elsewhere", kbRoot: "/kb", declined: []))
        #expect(!ForeignFolders.isNew("/work/app/sub", projectPaths: known, sessionFolder: "/elsewhere", kbRoot: "/kb", declined: []))
        #expect(!ForeignFolders.isNew("/work/other", projectPaths: known, sessionFolder: "/work/other", kbRoot: "/kb", declined: []))
        #expect(!ForeignFolders.isNew("/work/other", projectPaths: known, sessionFolder: "/work/app", kbRoot: "/kb", declined: ["/work/other"]))
        #expect(ForeignFolders.title("/work/shop-app") == "Shop-app")
    }

    /// Runs git in `dir`; the tests make their own repositories in a temporary folder.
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

    /// A temporary folder with a repository `app` and one commit.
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

    @Test func gitWorktreesOfAKnownRepositoryAreThatRepository() throws {
        let (root, app) = try Self.makeRepo()
        defer { try? FileManager.default.removeItem(at: root) }
        let numbered = root.appendingPathComponent("app-118")
        let elsewhere = root.appendingPathComponent("trees/feature")
        let claude = app.appendingPathComponent(".claude/worktrees/fix-login")
        try Self.git(app, "worktree", "add", "-q", "-b", "w118", numbered.path)
        try Self.git(app, "worktree", "add", "-q", "-b", "feature", elsewhere.path)
        try Self.git(app, "worktree", "add", "-q", "-b", "fix", claude.path)
        let known = [app.path]
        for wt in [numbered, elsewhere, claude] {
            let repo = try #require(ForeignFolders.repository(of: wt.appendingPathComponent("a.txt").path))
            #expect(ForeignFolders.mainRepository(of: repo, projectPaths: known) == ForeignFolders.real(app.path))
            #expect(!ForeignFolders.isNew(repo, projectPaths: known, sessionFolder: "/elsewhere", kbRoot: "/kb", declined: []))
        }
        // The same folder by its /private path, and a project path given with ~ or a trailing slash.
        let privateWT = "/private" + elsewhere.path
        if FileManager.default.fileExists(atPath: privateWT) {
            #expect(!ForeignFolders.isNew(privateWT, projectPaths: [app.path + "/"], sessionFolder: "/elsewhere", kbRoot: "/kb", declined: []))
        }
        // A session running in a worktree of an unknown repository isn't asked about that repository.
        #expect(!ForeignFolders.isNew(app.path, projectPaths: [], sessionFolder: elsewhere.path, kbRoot: "/kb", declined: []))
        #expect(ForeignFolders.isNew(app.path, projectPaths: [], sessionFolder: "/elsewhere", kbRoot: "/kb", declined: []))
    }

    @Test func numberedCopiesBesideAKnownRepositoryAreThatRepository() throws {
        let (root, app) = try Self.makeRepo()
        defer { try? FileManager.default.removeItem(at: root) }
        // A full clone named like a session's copy, not a worktree.
        let copy = root.appendingPathComponent("app-42")
        try Self.git(root, "clone", "-q", app.path, copy.path)
        #expect(!ForeignFolders.isNew(copy.path, projectPaths: [app.path], sessionFolder: "/elsewhere", kbRoot: "/kb", declined: []))
        // `app-v2` isn't a numbered copy, and `other-7` has nothing beside it.
        let v2 = root.appendingPathComponent("app-v2")
        let other = root.appendingPathComponent("other-7")
        for dir in [v2, other] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Self.git(dir, "init", "-q")
            #expect(ForeignFolders.isNew(dir.path, projectPaths: [app.path], sessionFolder: "/elsewhere", kbRoot: "/kb", declined: []))
        }
    }

    @Test func aRefusalCoversEveryCopyOfTheRepository() throws {
        let (root, app) = try Self.makeRepo()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("app-1")
        let second = root.appendingPathComponent("elsewhere/app-wt")
        try Self.git(app, "worktree", "add", "-q", "-b", "one", first.path)
        try Self.git(app, "worktree", "add", "-q", "-b", "two", second.path)
        // Saying Never for one worktree's main checkout covers the others and the main checkout.
        let refused = ForeignFolders.mainRepository(of: first.path)
        for path in [app.path, first.path, second.path] {
            #expect(!ForeignFolders.isNew(path, projectPaths: [], sessionFolder: "/elsewhere", kbRoot: "/kb", declined: [refused]))
        }
        // An older refusal saved for one worktree's own folder covers its repository too.
        #expect(!ForeignFolders.isNew(second.path, projectPaths: [], sessionFolder: "/elsewhere", kbRoot: "/kb", declined: [first.path]))
        #expect(ForeignFolders.isNew(app.path, projectPaths: [], sessionFolder: "/elsewhere", kbRoot: "/kb", declined: ["/work/other"]))
    }

    @Test func theStreamCarriesToolPathsOnlyForWork() {
        let edit = #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Edit","input":{"file_path":"/work/other/a.swift"}}]}}"#
        #expect(ClaudeStreamLine.parse(edit).contains(.toolPaths(["/work/other/a.swift"])))
        let read = #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Read","input":{"file_path":"/work/other/a.swift"}}]}}"#
        #expect(!ClaudeStreamLine.parse(read).contains { if case .toolPaths = $0 { true } else { false } })
    }
}

@Suite struct CanArchiveTests {
    @Test func aQuestionThatOnlyOffersArchivingSaysSo() {
        #expect(ArchiveOffer.isOffer(["Archive this session (Recommended)", "Keep it open"]))
        #expect(!ArchiveOffer.isOffer(["Yes, commit and push", "Not yet"]))
        #expect(SessionStatus.of(.waiting, pr: nil, workDone: true, archiveOnly: true) == .canArchive)
        #expect(SessionStatus.of(.waiting, pr: nil, workDone: true) == .needsInput)
        #expect(!SessionStatus.canArchive.needsUser)
        #expect(SessionBadges.of(.waiting, linked: false, known: true, pr: nil, item: nil, workDone: true, archiveOnly: true).activity == .canArchive)
    }
}

@Suite struct OutsideSourcesTests {
    @Test func otherAppsCountButMindWheelsOwnDoNot() {
        #expect(OutsideSessions.origin(entrypoint: "claude-vscode") == .other)
        #expect(OutsideSessions.origin(entrypoint: "sdk-cli") == nil)
        let h = OutsideSessions.Header(sessionID: "x", cwd: "/work/app", entrypoint: "cli", title: "T", firstPrompt: "T", started: nil)
        let projects = [KBProject(id: "app", title: "App", paths: ["/work/app"])]
        #expect(OutsideSessions.session(file: "/x/t1.jsonl", header: h, modified: Date(), projects: projects, known: [], sources: [.desktop]) == nil)
        #expect(OutsideSessions.session(file: "/x/t1.jsonl", header: h, modified: Date(), projects: projects, known: [], sources: [.terminal]) != nil)
    }

    @Test func defaultsShowTerminalAndDesktop() {
        let d = UserDefaults(suiteName: "outside-\(UUID().uuidString)")!
        #expect(OutsideSession.Origin.terminal.shown(d) && OutsideSession.Origin.desktop.shown(d) && !OutsideSession.Origin.other.shown(d))
        d.set(false, forKey: OutsideSession.Origin.terminal.shownKey)
        #expect(!OutsideSession.Origin.terminal.shown(d))
    }

    @Test func aSharedTranscriptSkipsMindWheelsOwnLines() {
        let lines = [
            #"{"type":"user","entrypoint":"claude-desktop","message":{"role":"user","content":"From desktop"}}"#,
            #"{"type":"user","entrypoint":"sdk-cli","message":{"role":"user","content":"From MindWheel"}}"#,
        ]
        #expect(ClaudeTranscript.entries(lines, skipping: "sdk-cli").map(\.text) == ["From desktop"])
        #expect(ClaudeTranscript.entries(lines).count == 2)
    }
}

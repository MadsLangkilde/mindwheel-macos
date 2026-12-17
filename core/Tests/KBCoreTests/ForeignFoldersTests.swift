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

    @Test func messagesNamePaths() {
        #expect(ForeignFolders.paths(inText: "Please look at ~/projects/other-app, and fix /work/x/y.") == ["~/projects/other-app", "/work/x/y"])
        #expect(ForeignFolders.paths(inText: "use a/b and / alone").isEmpty)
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

    @Test func theStreamCarriesToolPaths() {
        let line = #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Edit","input":{"file_path":"/work/other/a.swift"}}]}}"#
        #expect(ClaudeStreamLine.parse(line).contains(.toolPaths(["/work/other/a.swift"])))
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

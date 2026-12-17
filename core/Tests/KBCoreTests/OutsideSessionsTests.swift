import Foundation
import Testing
@testable import KBCore

@Suite struct OutsideSessionsTests {
    let projects = [
        KBProject(id: "app", title: "App", paths: ["/work/app"]),
        KBProject(id: "app-ios", title: "iOS", paths: ["/work/app/ios"]),
        KBProject(id: "kb", title: "KB", paths: []),
    ]

    func line(_ o: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: o), as: UTF8.self)
    }

    func user(_ text: String, cwd: String = "/work/app", entry: String = "cli", at: String = "2026-12-16T08:00:00.000Z") -> String {
        line(["type": "user", "sessionId": "s1", "cwd": cwd, "entrypoint": entry, "timestamp": at,
              "message": ["role": "user", "content": text]])
    }

    @Test func theMostSpecificFolderWinsAndWorktreesCount() {
        #expect(OutsideSessions.project(for: "/work/app", in: projects) == "app")
        #expect(OutsideSessions.project(for: "/work/app/.claude/worktrees/42", in: projects) == "app")
        #expect(OutsideSessions.project(for: "/work/app/ios/Sources", in: projects) == "app-ios")
        #expect(OutsideSessions.project(for: "/work/application", in: projects) == nil)
        #expect(OutsideSessions.project(for: "/elsewhere", in: projects) == nil)
    }

    @Test func onlyTerminalAndDesktopSessionsCount() {
        #expect(OutsideSessions.origin(entrypoint: "cli") == .terminal)
        #expect(OutsideSessions.origin(entrypoint: "claude-desktop") == .desktop)
        #expect(OutsideSessions.origin(entrypoint: "sdk-cli") == nil)
        #expect(OutsideSessions.origin(entrypoint: nil) == nil)
    }

    @Test func theTitleIsTheUsersThenClaudesThenTheFirstQuestion() {
        let first = user("Fix the login\nIt crashes on start")
        var h = OutsideSessions.header(head: [line(["type": "last-prompt", "sessionId": "s1"]), first])
        #expect(h.sessionID == "s1" && h.cwd == "/work/app" && h.entrypoint == "cli")
        #expect(h.title == "Fix the login")
        h = OutsideSessions.header(head: [first, line(["type": "ai-title", "aiTitle": "Login crash"])])
        #expect(h.title == "Login crash")
        h = OutsideSessions.header(head: [first, line(["type": "ai-title", "aiTitle": "Login crash"])],
                                   tail: [line(["type": "custom-title", "customTitle": "Mine"])])
        #expect(h.title == "Mine")
        // Claude Code's own notes aren't a question.
        h = OutsideSessions.header(head: [user("<local-command-stdout>ok</local-command-stdout>")])
        #expect(h.firstPrompt == nil)
    }

    @Test func scanFindsTerminalSessionsInTheProjectsFoldersOnly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("outside-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        func write(_ folder: String, _ id: String, _ lines: [String]) throws {
            let f = dir.appendingPathComponent(folder)
            try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
            try (lines.joined(separator: "\n") + "\n").write(to: f.appendingPathComponent(id + ".jsonl"), atomically: true, encoding: .utf8)
        }
        try write("-work-app", "t1", [user("From the terminal")])
        try write("-work-app", "mine", [user("MindWheel's own", entry: "sdk-cli")])
        try write("-work-app", "known", [user("Carried on already")])
        try write("-work-app--claude-worktrees-7", "d1", [user("From desktop", cwd: "/work/app/.claude/worktrees/7", entry: "claude-desktop")])
        try write("-elsewhere", "e1", [user("Not a project", cwd: "/elsewhere")])
        let first = OutsideSessions.scan(directory: dir, projects: projects, known: ["known"], cache: [:])
        #expect(Set(first.sessions.map(\.title)) == ["From the terminal", "From desktop"])
        #expect(Set(first.sessions.map(\.origin)) == [.terminal, .desktop])
        #expect(first.sessions.allSatisfy { $0.project == "app" })
        // Unchanged transcripts come from the cache.
        let again = OutsideSessions.scan(directory: dir, projects: projects, known: ["known"], cache: first.cache)
        #expect(again.sessions == first.sessions)
        // Old ones are left out.
        let later = OutsideSessions.scan(directory: dir, projects: projects, known: [], cache: [:], now: Date().addingTimeInterval(15 * 86_400))
        #expect(later.sessions.isEmpty)
    }
}

import Foundation
import KBCore
import Testing
@testable import KBEngine

final class FakeNotifier: Notifier {
    var shown: [MindWheelNotification] = []
    var front = false
    var appIsFrontmost: Bool { front }
    func notify(title: String, body: String, action: String?) {
        shown.append(MindWheelNotification(kind: .errors, title: title, body: body, action: action))
    }
    func notify(_ n: MindWheelNotification) { shown.append(n) }
}

/// MindWheel's own notifications go through the user's rules, say what happened in words, and new comments on the
/// user's pull request make its quiet session ask how to answer them.
@MainActor
@Suite(.serialized) struct NotificationEngineTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("kb-notify-\(UUID().uuidString)")
    let defaults = UserDefaults(suiteName: "kb-notify-\(UUID().uuidString)")!

    func makeEngine() throws -> (MindWheelEngine, FakeNotifier) {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try #"{"version": 1, "projects": [{"id": "alpha", "title": "Alpha", "paths": []}, {"id": "beta", "title": "Beta", "paths": []}]}"#
            .write(to: root.appendingPathComponent("kb.json"), atomically: true, encoding: .utf8)
        var platform = EnginePlatform(name: "Windows", machineWord: "PC", secrets: MemorySecretStore(), transport: FakeTransport(),
                                      defaults: defaults, pluginRoot: { "/nonexistent" })
        let notifier = FakeNotifier()
        platform.notifier = notifier
        let engine = MindWheelEngine(rootPath: root.path, platform: platform, remoteFolder: root.appendingPathComponent("remote"))
        engine.isolate(in: root.appendingPathComponent("data"))
        engine.reload()
        return (engine, notifier)
    }

    func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func theRulesDecideWhatIsShown() throws {
        let (engine, n) = try makeEngine()
        let s = engine.sessions.newSession(title: "Cart", project: "alpha", show: false, space: .build)
        #expect(engine.notify(.needsYou, title: "Cart", body: "Asks: Coral?", action: "session:\(s.id)", session: s.id))
        #expect(!engine.notify(.prComments, title: "Cart", body: "2 new comments", action: nil, session: s.id), "one per session in ten minutes")
        #expect(engine.notify(.permission, title: "Cart", body: "Needs your OK", action: nil, session: s.id), "a newer ask replaces the old one")
        #expect(n.shown.map(\.id) == ["asks-\(s.id)", "asks-\(s.id)"])
        #expect(!engine.notify(.sessionDone, title: "Cart", body: "Finished", action: nil), "off by default")
        n.front = true
        #expect(!engine.notify(.needsYou, title: "Other", body: "Asks", action: nil))
        n.front = false
        engine.notificationRules.mutedScopes = ["beta"]
        let b = engine.sessions.newSession(title: "Beta work", project: "beta", show: false, space: .build)
        #expect(!engine.notify(.needsYou, title: "Beta work", body: "Asks", action: nil, session: b.id))
        #expect(NotificationRules.load(defaults: defaults).mutedScopes == ["beta"], "saved in the engine's preferences")
        #expect(n.shown.count == 2)
        #expect(engine.notify(.limit, title: "Limit", body: "OK", action: nil))
        #expect(n.shown.last?.body == "MindWheel has something for you.", "never just OK")
    }

    @Test func aSessionThatStartsWaitingSaysWhatItAsks() throws {
        let (engine, n) = try makeEngine()
        let s = engine.sessions.newSession(title: "#7 Cart", project: "alpha", about: "wi:7", show: false, space: .build)
        s.chat.items.append(.init(role: .user, text: "Pick a colour"))
        s.chat.items.append(.init(role: .assistant, text: "Should the cart illustration use the coral accent?\n\n```choices\nYes\nNo\n```"))
        engine.sessions.remoteChanged(s)
        let shown = try #require(n.shown.last)
        #expect(shown.kind == .needsYou && shown.title == "#7 Cart" && shown.action == "session:\(s.id)")
        #expect(shown.body == "Asks: Should the cart illustration use the coral accent?")
        engine.sessions.remoteChanged(s)
        #expect(n.shown.count == 1, "once while it waits")

        let t = engine.sessions.newSession(title: "#8 Pay", project: "alpha", about: "wi:8", show: false, space: .build)
        t.trackerAsk = TrackerAsk(workItem: 8, title: "Pay", type: "Bug", event: .start, current: "New", suggested: "Active",
                                  states: [], tags: [], scope: "alpha", scopeTitle: "Alpha", tracker: "Azure DevOps")
        engine.sessions.remoteChanged(t)
        #expect(n.shown.last?.kind == .workItemAsk)
        #expect(n.shown.last?.body == "Asks whether to move #8 to Active on the board.")
    }

    @Test func theRulesActionReadsAndChangesThemAndSendsATest() async throws {
        let (engine, n) = try makeEngine()
        let got = try await engine.actions.run("notifications.rules", ["set": ["kinds": ["sessionDone": true, "needsYou": false],
                                                                               "quietHours": true, "quietFrom": "21:30", "perSessionMinutes": 5,
                                                                               "mutedScopes": ["alpha"]], "test": true], channel: .ui)
        guard case .done(let r) = got else { Issue.record("not done: \(got)"); return }
        #expect(r.speech == "Sent a test notification." && n.shown.count == 1)
        let kinds = r.data["kinds"]?.array ?? []
        #expect(kinds.count == NotificationKind.allCases.count)
        #expect(kinds.first { $0["id"]?.string == "sessionDone" }?["on"]?.bool == true)
        #expect(kinds.first { $0["id"]?.string == "needsYou" }?["on"]?.bool == false)
        #expect(r.data["quietFrom"]?.string == "21:30" && r.data["quietTo"]?.string == "07:00" && r.data["quietHours"]?.bool == true)
        #expect(r.data["perSessionMinutes"]?.int == 5 && r.data["mutedScopes"]?.strings == ["alpha"])
        #expect(r.data["projects"]?.array?.count == 2)
        #expect(engine.notificationRules.isOn(.sessionDone))
        let wrong = try await engine.actions.run("notifications.rules", ["set": ["kinds": ["nope": true]]], channel: .ui)
        guard case .failed(let why) = wrong else { Issue.record("not refused: \(wrong)"); return }
        #expect(why.hasPrefix("There's no kind nope."))
    }

    func myPR(comments: [(String, String)], open: Int) -> PullRequest {
        PullRequest(id: 42, title: "Apple Pay", scope: "alpha", openThreads: open,
                    othersComments: comments.map { PullRequest.CommentMark(author: $0.0, date: $0.1) })
    }

    @Test func newCommentsMakeAQuietSessionAskHowToAnswerButNotABusyOne() async throws {
        let (engine, n) = try makeEngine()
        let claude = ScriptedClaude()
        let s = engine.sessions.newSession(title: "!42 Apple Pay", project: "alpha", about: "mypr:42", show: false, space: .build)
        try s.chat.start(process: claude, mode: "session")
        s.claudeSessionID = "c1"
        let first = myPR(comments: [("Dana Holm", "2026-12-17T09:00:00Z")], open: 1)
        engine.tracker.pullRequests = PullRequestList(prs: [first])
        engine.tracker.followComments([first])
        #expect(claude.messages.isEmpty, "the first look only remembers")

        engine.sessions.send("Keep going", in: s)
        let newer = myPR(comments: [("Dana Holm", "2026-12-17T10:00:00Z"), ("Dana Holm", "2026-12-17T09:30:00Z"), ("Dana Holm", "2026-12-17T09:00:00Z")], open: 2)
        engine.tracker.pullRequests = PullRequestList(prs: [newer])
        engine.tracker.followComments([newer])
        #expect(claude.messages == ["Keep going"] && s.inbox.isEmpty, "a busy session isn't interrupted")
        #expect(n.shown.isEmpty)

        claude.finishTurn("Working on it.")
        await waitUntil { !s.chat.isBusy }
        engine.tracker.followComments([newer])
        let told = try #require(claude.messages.last)
        #expect(claude.messages.count == 2 && told.contains("2 new comments from Dana on !42") && told.contains("kb pr show 42"))
        #expect(n.shown.last?.kind == .prComments && n.shown.last?.body == "2 new comments from Dana on !42. It asks how to answer.")
        engine.tracker.followComments([newer])
        #expect(claude.messages.count == 2, "told once")

        claude.finishTurn("Dana asks for a rename.\\n\\n```choices\\n" + PRCommentWatch.options.joined(separator: "\\n") + "\\n```")
        await waitUntil { !s.chat.isBusy }
        engine.sessions.send(PRCommentWatch.showFirst, in: s)
        #expect(claude.messages.last == PRCommentWatch.showFirst)
        claude.finishTurn("Here they are.\\n\\n```choices\\n" + PRCommentWatch.options.joined(separator: "\\n") + "\\n```")
        await waitUntil { !s.chat.isBusy }
        engine.sessions.send(PRCommentsMode.simpleOnly.title, in: s)
        #expect(claude.messages.last == PRCommentsMode.simpleOnly.prompt(newer), "the choice runs the existing handling")
        #expect(s.chat.items.last { $0.role == .user }?.text == PRCommentsMode.simpleOnly.title)
    }
}

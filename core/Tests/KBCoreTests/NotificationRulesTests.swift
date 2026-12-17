import Foundation
import Testing
@testable import KBCore

@Suite struct NotificationRulesTests {
    let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    func at(_ hour: Int, _ minute: Int = 0) -> Date {
        utc.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: hour, minute: minute))!
    }

    @Test func theDefaultsCoverOnlyWhatMatters() {
        let r = NotificationRules()
        let on = NotificationKind.allCases.filter(r.isOn).map(\.rawValue)
        #expect(on == ["needsYou", "permission", "factoryQuestion", "reviewReady", "prComments", "buildFailed", "limit", "workItemAsk"])
        #expect(r.onlyInBackground && r.perSessionMinutes == 10 && !r.quietHours && r.mutedScopes.isEmpty)
    }

    @Test func kindsTurnOnAndOffAndOnlyChangesAreKept() {
        var r = NotificationRules()
        r.set(.sessionDone, on: true)
        r.set(.needsYou, on: false)
        #expect(r.isOn(.sessionDone) && !r.isOn(.needsYou))
        #expect(r.kinds == ["sessionDone": true, "needsYou": false])
        r.set(.needsYou, on: true)
        #expect(r.kinds == ["sessionDone": true])
        #expect(!r.decide(.prMerged, scope: nil, sessionID: nil, now: at(12), frontmost: false, lastSent: nil, calendar: utc))
    }

    @Test func nothingShowsWhileMindWheelIsInFrontUnlessAsked() {
        var r = NotificationRules()
        #expect(!r.decide(.needsYou, scope: nil, sessionID: "s", now: at(12), frontmost: true, lastSent: nil, calendar: utc))
        #expect(r.decide(.needsYou, scope: nil, sessionID: "s", now: at(12), frontmost: false, lastSent: nil, calendar: utc))
        r.onlyInBackground = false
        #expect(r.decide(.needsYou, scope: nil, sessionID: "s", now: at(12), frontmost: true, lastSent: nil, calendar: utc))
    }

    @Test func atMostOnePerSessionInTheWindowButANewerAskReplacesTheOldOne() {
        var r = NotificationRules()
        let sent = NotificationRules.Sent(at: at(12), kind: .needsYou)
        #expect(!r.decide(.prComments, scope: nil, sessionID: "s", now: at(12, 5), frontmost: false, lastSent: sent, calendar: utc))
        #expect(r.decide(.prComments, scope: nil, sessionID: "s", now: at(12, 11), frontmost: false, lastSent: sent, calendar: utc))
        #expect(r.decide(.permission, scope: nil, sessionID: "s", now: at(12, 5), frontmost: false, lastSent: sent, calendar: utc))
        #expect(r.replaces(.permission, lastSent: sent, now: at(12, 5)))
        #expect(!r.replaces(.permission, lastSent: sent, now: at(12, 20)))
        #expect(r.decide(.prComments, scope: nil, sessionID: "other", now: at(12, 5), frontmost: false, lastSent: nil, calendar: utc))
        r.perSessionMinutes = 0
        #expect(r.decide(.prComments, scope: nil, sessionID: "s", now: at(12, 1), frontmost: false, lastSent: sent, calendar: utc))
    }

    @Test func quietHoursHoldBackEverythingButTheLimit() {
        var r = NotificationRules()
        r.quietHours = true
        r.quietFrom = 22 * 60
        r.quietTo = 7 * 60
        #expect(r.inQuietHours(at(23), calendar: utc) && r.inQuietHours(at(6, 59), calendar: utc))
        #expect(!r.inQuietHours(at(7), calendar: utc) && !r.inQuietHours(at(12), calendar: utc))
        #expect(!r.decide(.needsYou, scope: nil, sessionID: nil, now: at(23), frontmost: false, lastSent: nil, calendar: utc))
        #expect(r.decide(.limit, scope: nil, sessionID: nil, now: at(23), frontmost: false, lastSent: nil, calendar: utc))
        r.quietFrom = 12 * 60
        r.quietTo = 13 * 60
        #expect(r.inQuietHours(at(12, 30), calendar: utc) && !r.inQuietHours(at(23), calendar: utc))
    }

    @Test func mutedProjectsAreLeftOut() {
        var r = NotificationRules()
        r.mutedScopes = ["shop"]
        #expect(!r.decide(.needsYou, scope: "shop", sessionID: nil, now: at(12), frontmost: false, lastSent: nil, calendar: utc))
        #expect(r.decide(.needsYou, scope: "web", sessionID: nil, now: at(12), frontmost: false, lastSent: nil, calendar: utc))
    }

    @Test func theRulesAreSavedAsJSONAndOldOnesKeepTheirDefaults() throws {
        let d = UserDefaults(suiteName: "notif-\(UUID().uuidString)")!
        var r = NotificationRules()
        r.set(.errors, on: true)
        r.quietHours = true
        r.mutedScopes = ["a"]
        r.save(defaults: d)
        #expect(NotificationRules.load(defaults: d) == r)
        let partial = try JSONDecoder().decode(NotificationRules.self, from: Data(#"{"quietHours": true}"#.utf8))
        #expect(partial.quietHours && partial.onlyInBackground && partial.perSessionMinutes == 10)
        #expect(NotificationRules.clock(7 * 60 + 5) == "07:05" && NotificationRules.minute("22:30") == 22 * 60 + 30)
        #expect(NotificationRules.minute("25:00") == nil)
    }

    @Test func notificationsAreNeverJustOK() {
        #expect(MindWheelNotification.readable("OK", fallback: "Finished.") == "Finished.")
        #expect(MindWheelNotification.readable("  ", fallback: "Finished.") == "Finished.")
        #expect(MindWheelNotification.readable("Asks: Coral?", fallback: "x") == "Asks: Coral?")
    }

    // MARK: New comments on a pull request

    func pr(open: Int, comments: [(String, String)]) -> PullRequest {
        PullRequest(id: 4211, title: "Apple Pay", openThreads: open,
                    othersComments: comments.map { PullRequest.CommentMark(author: $0.0, date: $0.1) })
    }

    @Test func newCommentsByOthersAndNewThreadsAreNewsSinceTheBaseline() throws {
        let first = pr(open: 1, comments: [("Dana Holm", "2026-12-17T09:00:00Z")])
        let base = PRCommentWatch.baseline(first)
        #expect(base == .init(openThreads: 1, latest: "2026-12-17T09:00:00Z"))
        #expect(PRCommentWatch.news(first, since: base) == nil)

        let later = pr(open: 2, comments: [("Dana Holm", "2026-12-17T11:00:00Z"), ("Dana Holm", "2026-12-17T10:00:00Z"),
                                           ("Dana Holm", "2026-12-17T09:00:00Z")])
        let news = try #require(PRCommentWatch.news(later, since: base))
        #expect(news == .init(newThreads: 1, newComments: 2, authors: ["Dana Holm"]))
        #expect(PRCommentWatch.sentence(news, pr: 4211) == "2 new comments from Dana on !4211")

        let resolved = pr(open: 0, comments: [("Dana Holm", "2026-12-17T09:00:00Z")])
        #expect(PRCommentWatch.news(resolved, since: base) == nil, "resolving threads isn't news")
        #expect(PRCommentWatch.news(pr(open: 3, comments: []), since: base) == nil, "a thread of the author's own isn't news")
        let firstComment = PRCommentWatch.news(pr(open: 1, comments: [("Bo", "2026-12-17T08:00:00Z")]), since: .init(openThreads: 1, latest: ""))
        #expect(firstComment?.authors == ["Bo"])
        let oldKB = PRCommentWatch.news(PullRequest(id: 7, title: "x", openThreads: 2), since: .init(openThreads: 1, latest: ""))
        #expect(oldKB.map { PRCommentWatch.sentence($0, pr: 7) } == "1 new comment thread on !7")
    }

    @Test func theSessionIsAskedWithTheModesAndWhatTheyMean() {
        let p = PRCommentWatch.prompt(pr(open: 2, comments: []), news: .init(newThreads: 1, newComments: 1, authors: ["Bo"]))
        for o in PRCommentWatch.options { #expect(p.contains("- " + o)) }
        #expect(p.contains("kb pr show 4211") && p.contains("Change nothing"))
        #expect(PRCommentWatch.options.suffix(2) == ["Show me the comments first", "Later"])
        #expect(PRCommentWatch.mode(answer: "Handle All Without Asking (Recommended)") == .all)
        #expect(PRCommentWatch.mode(answer: "Later") == nil)
        #expect(PRCommentWatch.showsFirst("Show me the comments first"))
    }
}

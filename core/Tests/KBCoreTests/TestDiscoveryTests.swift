import Foundation
import Testing
@testable import KBCore

@Suite struct TestDiscoveryTests {
    @Test func pathsInInstructionsBecomeFolders() {
        let text = "Twins run in `~/projects/app-ios` and ../app-android, logs in /Users/me/logs/x."
        let p = TestDiscovery.paths(in: text, base: "/Users/me/projects/hub", home: "/Users/me")
        #expect(p == ["/Users/me/projects/app-ios", "/Users/me/projects/app-android", "/Users/me/logs/x"])
    }

    @Test func aFolderBelongsToTheNearestRepository() {
        let repos: Set<String> = ["/r", "/r/sub"]
        #expect(TestDiscovery.repoRoot("/r/sub/src/a", isRepo: repos.contains) == "/r/sub")
        #expect(TestDiscovery.repoRoot("/r/other", isRepo: repos.contains) == "/r")
        #expect(TestDiscovery.repoRoot("/x/y", isRepo: repos.contains) == "/x/y")
    }

    @Test func claudesAnswerKeepsOnlyTheFoldersItWasShown() {
        let c = [TestDiscovery.Candidate(path: "/p/ios", found: [.ios], why: "a session worked here"),
                 TestDiscovery.Candidate(path: "/p/android", found: [.android], why: "a session worked here")]
        let reply = #"{"summary": "It runs sessions in both apps.", "targets": [{"title": "iOS app", "type": "ios", "path": "/p/ios"}, {"title": "Android app", "type": "android", "path": "/p/android"}, {"title": "Elsewhere", "type": "web", "path": "/q"}, {"title": "iOS again", "type": "ios", "path": "/p/ios"}]}"#
        let r = TestDiscovery.parse(reply, candidates: c, fingerprint: "f")
        #expect(r?.targets.map(\.title) == ["iOS app", "Android app"])
        #expect(r?.summary == "It runs sessions in both apps.")
        #expect(TestDiscovery.parse("nope", candidates: c, fingerprint: "f") == nil)
        #expect(TestDiscovery.fallback(c, fingerprint: "f").targets.map(\.type) == [.ios, .android])
        #expect(TestDiscovery.fingerprint(c) == TestDiscovery.fingerprint(c.reversed()))
    }

    @Test func theAskNamesEverythingFound() {
        let found = [TestDiscovery.Found(title: "iOS app", type: .ios, path: "/a"), TestDiscovery.Found(title: "Android app", type: .android, path: "/b")]
        #expect(TestDiscovery.question(found) == "Set up testing for the iOS app and the Android app?")
        #expect(TestDiscovery.question(Array(found.prefix(1))) == nil)
        #expect(TestDiscovery.setUpTitle(2) == "Set Up Both")
        #expect(TestDiscovery.setUpTitle(3) == "Set Up All 3")
        #expect(TestDiscovery.setUpTitle(1) == "Set Up Testing")
    }

    @Test func notNowHoldsForThreeDaysAndOnlyLeadsAsk() {
        var ask = TestAsk()
        var plan = ScopeTestPlan()
        let now = Date(timeIntervalSince1970: 1_000_000)
        ask.notNow("s", plan: &plan, now: now)
        #expect(!TestAsk().shouldAsk(scope: "s", plan: plan, now: now.addingTimeInterval(2 * 86_400)))
        #expect(TestAsk().shouldAsk(scope: "s", plan: plan, now: now.addingTimeInterval(4 * 86_400)))
        #expect(TestAsk.asks(role: .lead) && TestAsk.asks(role: .solo))
        #expect(!TestAsk.asks(role: .member) && !TestAsk.asks(role: .overseer))
        let saved = try? JSONDecoder().decode(ScopeTestPlan.self, from: JSONEncoder().encode(plan))
        #expect(saved?.askAgainAfter == plan.askAgainAfter)
    }
}

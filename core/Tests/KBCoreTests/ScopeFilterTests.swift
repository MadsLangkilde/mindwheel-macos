import Foundation
import Testing
@testable import KBCore

struct ScopeFilterTests {
    func index(split: Bool = true) -> KBIndex {
        var i = KBIndex(root: URL(fileURLWithPath: "/tmp/none"), projects: [
            KBProject(id: "all", title: "Overview", group: "p", wide: true),
            KBProject(id: "android", title: "Android", paths: ["~/a"], group: "p", wide: false),
            KBProject(id: "ios", title: "iOS", paths: ["~/i"], group: "p", wide: false),
            KBProject(id: "mobile", title: "Mobile", group: "p", wide: false, includes: ["android", "ios"]),
            KBProject(id: "web", title: "Web", paths: ["~/w"], group: "q", wide: false),
        ], entries: [:])
        i.overviewSpansAll = split
        return i
    }

    @Test func aScopeShowsItselfAndWhatItIncludes() {
        let f = ScopeFilter(index(), scope: "mobile")
        #expect(f.shows("android"))
        #expect(f.shows("mobile"))
        #expect(!f.shows("web"))
        #expect(!f.shows(nil))
        #expect(f.shows(nil, unscoped: true))
        #expect(f.shows(any: ["web", "ios"]))
        #expect(!f.shows(any: ["web"]))
        #expect(!f.shows(any: []))
    }

    @Test func theOverviewThatSpansEverythingShowsEverything() {
        let f = ScopeFilter(index(), scope: "all")
        #expect(f.showsEverything)
        #expect(f.shows("web") && f.shows(nil) && f.shows(any: []))
        #expect(!ScopeFilter(index(split: false), scope: "all").shows("web"))
        #expect(ScopeFilter(index(split: false), scope: "all").shows("ios"))
    }

    @Test func aRequestWithoutAScopeWantsEverything() {
        #expect(ScopeFilter.of(index(), param: nil).showsEverything)
        #expect(ScopeFilter.of(index(), param: "").showsEverything)
        #expect(ScopeFilter.of(index(), param: "gone") == ScopeFilter(visible: ["gone"]))
        #expect(ScopeFilter.of(index(), param: "ios") == ScopeFilter(visible: ["ios"]))
    }

    @Test func aReminderShowsInItsScopeAndOneOfNoScopeOnlyWithEverything() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kb-reminders-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let own = try Reminders.create(title: "Ship the beta", due: "", project: "android", root: root)
        let personal = try Reminders.create(title: "Call the dentist", due: "", root: root)
        let gone = try Reminders.create(title: "Old project", due: "", project: "removed", root: root)
        let mobile = ScopeFilter(index(), scope: "mobile")
        #expect(mobile.shows(own))
        #expect(!mobile.shows(personal) && !mobile.shows(gone))
        #expect(!ScopeFilter(index(), scope: "web").shows(own))
        #expect(ScopeFilter(index(), scope: "all").shows(personal))
        #expect(ScopeFilter.everything.shows(gone))
    }

    @Test func filtersThatShowTheSameShareAKey() {
        #expect(ScopeFilter(visible: ["ios", "android"]).key == ScopeFilter(visible: ["android", "ios"]).key)
        #expect(ScopeFilter.everything.key != ScopeFilter(visible: []).key)
    }

    @Test func aRepositoryBelongsToTheScopeWhoseRemotesNameIt() {
        let i = KBIndex(root: URL(fileURLWithPath: "/tmp/none"), projects: [
            KBProject(id: "android", title: "Android", remotes: ["https://dev.azure.com/o/p/_git/app-android"], group: "p", wide: false),
            KBProject(id: "web", title: "Web", remotes: ["git@github.com:o/site.git"], group: "q", wide: false),
        ], entries: [:])
        #expect(i.scope(ofRepo: "app-android") == "android")
        #expect(i.scope(ofRepo: "app") == nil)
        #expect(i.scope(ofRepo: "") == nil)
    }

    @Test func helloSaysWhatEachScopeShows() {
        let i = index()
        #expect(i.scopeShows("all") == nil)
        #expect(i.scopeShows("mobile") == ["android", "ios", "mobile"])
        #expect(i.scopeShows("web") == ["web"])
        #expect(index(split: false).scopeShows("all") == ["all", "android", "ios", "mobile"])
    }
}

import Testing
@testable import KBCore

struct FolderIntentTests {
    @Test func onlyAClearYesCounts() {
        #expect(FolderIntent.isYes("YES"))
        #expect(FolderIntent.isYes(" yes."))
        #expect(!FolderIntent.isYes("NO"))
        #expect(!FolderIntent.isYes("Yesterday they asked"))
        #expect(!FolderIntent.isYes(""))
        #expect(!FolderIntent.isYes(nil))
    }

    @Test func thePromptHasTheNewestMessagesCut() {
        let long = String(repeating: "a", count: 700)
        let p = FolderIntent.prompt(repo: "/r/Harbor_src", title: "Harbor", userMessages: (1...10).map { "m\($0)" } + [long])
        #expect(p.contains("“Harbor”"))
        #expect(!p.contains("- m3\n"))
        #expect(p.contains("- m4"))
        #expect(p.contains(String(repeating: "a", count: 600) + "…"))
        #expect(!p.contains(String(repeating: "a", count: 601)))
    }
}

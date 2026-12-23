import Foundation
import Testing
@testable import KBCore

@Suite struct TextCacheTests {
    @Test func keepsWhatIsStillInUseAcrossAGeneration() {
        let cache = TextCache<Int>(limit: 2)
        cache.store("a", 1)
        cache.store("b", 2)
        cache.store("c", 3)
        #expect(cache.value("a") == 1)
        cache.store("d", 4)
        cache.store("e", 5)
        #expect(cache.value("a") == 1)
        #expect(cache.value("b") == nil)
        #expect(cache.value("e") == 5)
    }

    @Test func parsingTheSameReplyAgainGivesTheSameBlocks() {
        let reply = "Which one?\n\n```choices\nA (Recommended)\nB\n```"
        let first = MarkdownBlocks.parse(reply)
        #expect(MarkdownBlocks.parse(reply) == first)
        #expect(MarkdownBlocks.parse(reply) == MarkdownBlocks.parseText(reply))
        #expect(MarkdownBlocks.trailingChoices(reply)?.options == ["A (Recommended)", "B"])
    }

    @Test func onlyAFencedReplyCanAsk() {
        #expect(!MarkdownBlocks.hasFence("Plain text with `code` and ``two``."))
        #expect(MarkdownBlocks.hasFence("Text\n```choices\nA\n```"))
        #expect(MarkdownBlocks.trailingChoices("Which one? A or B?") == nil)
        #expect(!OpenQuestion.waitsOnUser("Done, all tests pass."))
    }
}

@Suite struct TrackerFilesTests {
    @Test func changesWhenABoardIsWrittenOrAnEntryGetsItsNumber() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("trackerfiles-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let board = dir.appendingPathComponent("work.json")
        let missing = dir.appendingPathComponent("other/work.json")
        let empty = TrackerFiles.signature(boards: [board, missing], workItems: [])
        try Data(#"{"items":[]}"#.utf8).write(to: board)
        let one = TrackerFiles.signature(boards: [board, missing], workItems: [])
        #expect(one != empty)
        try Data(#"{"items":[{"id":74}]}"#.utf8).write(to: board)
        #expect(TrackerFiles.signature(boards: [board, missing], workItems: []) != one)
        let numbered = TrackerFiles.signature(boards: [board], workItems: ["a/backlog/x=12"])
        #expect(numbered != TrackerFiles.signature(boards: [board], workItems: []))
        #expect(numbered == TrackerFiles.signature(boards: [board], workItems: ["a/backlog/x=12"]))
    }
}

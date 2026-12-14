import Foundation
import Testing
@testable import KBCore

@Suite struct UpdateDownloadTests {
    let hash = String(repeating: "ab", count: 32)

    func feed(_ macos: String) throws -> ReleaseFeed {
        try ReleaseFeed.decode(Data(#"{"page": "https://x.example/", "releases": [{"version": "9.0.0", "platforms": {"macos": \#(macos)}}]}"#.utf8))
    }

    @Test func readsTheChecksumAndSize() throws {
        let f = try feed(#"{"url": "https://x.example/MindWheel-9.0.0.dmg", "sha256": "\#(hash.uppercased())", "size": 123}"#)
        let d = try #require(f.releases.first?.platforms["macos"])
        #expect(d.sha256 == hash)
        #expect(d.size == 123)
        let offer = try #require(UpdateOffer(feed: f, running: AppVersion("1.0")!, platform: "macos"))
        #expect(offer.sha256 == hash)
        #expect(offer.fileName == "MindWheel-9.0.0.dmg")
    }

    @Test func aPlaceholderOrNoChecksumIsNone() throws {
        for json in [#"{"url": "https://x.example/a.dmg", "sha256": "…"}"#, #"{"url": "https://x.example/a.dmg"}"#,
                     #"{"url": "https://x.example/a.dmg", "sha256": 5}"#] {
            let offer = try #require(UpdateOffer(feed: try feed(json), running: AppVersion("1.0")!, platform: "macos"))
            #expect(offer.sha256 == nil)
        }
    }

    @Test func noChecksumWhenTheOfferIsTheProductPage() throws {
        let offer = try #require(UpdateOffer(feed: try feed(#"{"store": "https://apps.example/x", "sha256": "\#(hash)"}"#),
                                             running: AppVersion("1.0")!, platform: "macos"))
        #expect(offer.downloadURL?.absoluteString == "https://x.example/")
        #expect(offer.sha256 == nil)
    }

    @Test func checksAFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("dl-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("hello".utf8).write(to: file)
        let right = "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
        #expect(UpdateCheck.matches(file: file, sha256: right))
        #expect(UpdateCheck.matches(file: file, sha256: right.uppercased()))
        #expect(!UpdateCheck.matches(file: file, sha256: hash))
        #expect(!UpdateCheck.matches(file: file.appendingPathExtension("gone"), sha256: right))
    }

    @Test func aCustomFeed() {
        #expect(UpdateCheck.feed(custom: nil) == UpdateCheck.feedURL)
        #expect(UpdateCheck.feed(custom: "  ") == UpdateCheck.feedURL)
        #expect(UpdateCheck.feed(custom: "file:///etc/passwd") == UpdateCheck.feedURL)
        #expect(UpdateCheck.feed(custom: "https://updates.team.example/releases.json").host == "updates.team.example")
    }

    @Test func aTakenNameGetsANumber() {
        let folder = URL(fileURLWithPath: "/d")
        #expect(UpdateCheck.destination(for: "M.dmg", in: folder) { _ in false }.path == "/d/M.dmg")
        #expect(UpdateCheck.destination(for: "M.dmg", in: folder) { $0 == "/d/M.dmg" || $0 == "/d/M 2.dmg" }.path == "/d/M 3.dmg")
    }
}

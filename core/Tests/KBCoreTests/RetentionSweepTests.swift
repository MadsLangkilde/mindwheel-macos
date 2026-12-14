import Foundation
import Testing
@testable import KBCore

@Suite struct RetentionSweepTests {
    @Test func deletesWhatIsOlderThanThePolicyAllows() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("retention-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmp) }
        let root = tmp.appendingPathComponent("kb")
        let meetings = root.appendingPathComponent("a/meetings")
        let old = meetings.appendingPathComponent("2026-01-01-old.files/transcript.md")
        let fresh = meetings.appendingPathComponent("2026-12-13-new.files/transcript.md")
        let notes = meetings.appendingPathComponent("2026-01-01-old.md")
        let data = tmp.appendingPathComponent("data")
        let oldImage = data.appendingPathComponent("attachments/s1/Pasted image.png")
        let newImage = data.appendingPathComponent("attachments/s2/Pasted image.png")
        for url in [old, fresh, notes, oldImage, newImage] {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        }
        let longAgo = Date().addingTimeInterval(-40 * 86_400)
        for url in [old, notes, oldImage] { try fm.setAttributes([.modificationDate: longAgo], ofItemAtPath: url.path) }

        var policy = MindWheelPolicy()
        #expect(RetentionSweep.run(policy: policy, root: root, attachmentsBase: data).isEmpty)
        policy.transcriptsDays = 30
        policy.pastedImagesDays = 30
        let r = RetentionSweep.run(policy: policy, root: root, attachmentsBase: data)
        #expect(r == RetentionSweep.Result(transcripts: 1, images: 1))
        #expect(!fm.fileExists(atPath: old.path) && fm.fileExists(atPath: fresh.path))
        #expect(fm.fileExists(atPath: notes.path))
        #expect(!fm.fileExists(atPath: oldImage.deletingLastPathComponent().path))
        #expect(fm.fileExists(atPath: newImage.path))
    }
}

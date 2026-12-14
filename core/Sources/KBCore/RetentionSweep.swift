import Foundation

/// The policy's retention: meeting transcripts (`<meeting>.files/transcript.md`) and images pasted into sessions
/// (`<app data>/attachments/<session>/`) older than the policy allows are deleted. Notes, summaries and the meeting
/// itself stay. Only the instance's policy counts here, since these files aren't tied to one repository.
public enum RetentionSweep {
    public struct Result: Equatable, Sendable {
        public var transcripts = 0
        public var images = 0
        public var isEmpty: Bool { transcripts == 0 && images == 0 }
    }

    public static func run(policy: MindWheelPolicy, root: URL, attachmentsBase: URL, now: Date = Date(),
                           fileManager fm: FileManager = .default) -> Result {
        var out = Result()
        if let days = policy.transcriptsDays {
            let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
            for url in files(under: root, fm: fm) where url.lastPathComponent == MeetingTranscriptFile.name
                && url.deletingLastPathComponent().lastPathComponent.hasSuffix(".files") && modified(url, fm) < cutoff {
                if (try? fm.removeItem(at: url)) != nil { out.transcripts += 1 }
            }
        }
        if let days = policy.pastedImagesDays {
            let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
            let base = attachmentsBase.appendingPathComponent("attachments")
            for url in files(under: base, fm: fm) where modified(url, fm) < cutoff {
                if (try? fm.removeItem(at: url)) != nil { out.images += 1 }
            }
            for dir in (try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? []
                where ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? ["x"]).isEmpty {
                try? fm.removeItem(at: dir)
            }
        }
        return out
    }

    static func files(under dir: URL, fm: FileManager) -> [URL] {
        guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
                                    options: [.skipsHiddenFiles]) else { return [] }
        return e.compactMap { $0 as? URL }.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
    }

    static func modified(_ url: URL, _ fm: FileManager) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantFuture
    }
}

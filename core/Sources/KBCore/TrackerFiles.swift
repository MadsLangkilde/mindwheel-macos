import Foundation

/// What a work item made outside the app leaves in the knowledge base: a session's `kb work add` changes its board's
/// `work.json`, and `kb backlog create` gives the backlog entry its work item number. When this changes, the app's
/// copy of the backlog is behind and is fetched again, so a factory's Up next shows the new items within seconds.
public enum TrackerFiles {
    public static func signature(index: KBIndex, root: URL) -> String {
        let boards = Set(index.projects.map { LocalTracker.url(scope: $0.id, root: root) })
        let numbered = index.entries.values.filter { $0.section == .backlog }.compactMap { e in
            e.field("work_item").map { "\(e.id)=\($0)" }
        }
        return signature(boards: Array(boards), workItems: numbered)
    }

    /// `boards`: the `work.json` files, missing ones left out; `workItems`: each backlog entry with its number.
    public static func signature(boards: [URL], workItems: [String]) -> String {
        var parts: [String] = []
        for url in boards.sorted(by: { $0.path < $1.path }) {
            guard let a = try? FileManager.default.attributesOfItem(atPath: url.path) else { continue }
            let size = (a[.size] as? NSNumber)?.intValue ?? 0
            let changed = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            parts.append("\(url.path) \(size) \(changed)")
        }
        return (parts + workItems.sorted()).joined(separator: "\n")
    }
}

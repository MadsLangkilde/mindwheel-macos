import Foundation

/// A session's folder removed on purpose outside MindWheel (a worktree deleted, a checkout taken away): the folder is
/// missing while the folder it sat in is still there. A folder on a drive that isn't mounted doesn't count.
public enum FolderGone {
    public static func isGone(_ folder: URL, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> Bool {
        let url = folder.standardizedFileURL
        guard url.path != "/", !exists(url.path) else { return false }
        return exists(url.deletingLastPathComponent().path)
    }

    /// What the lead hears when sessions under it were archived because their folders are gone.
    public static func leadNote(_ titles: [String]) -> String {
        let names = titles.map { "“\($0)”" }.joined(separator: ", ")
        let one = titles.count == 1
        return "\(names) \(one ? "was" : "were") cleaned up outside MindWheel: \(one ? "its folder (worktree) was" : "their folders (worktrees) were") deleted and \(one ? "its session isn't" : "their sessions aren't") running, so MindWheel archived \(one ? "it" : "them"). Treat that as deliberate: don't rebuild or restart \(one ? "it" : "them") unless the user asks. Reply in one line."
    }
}

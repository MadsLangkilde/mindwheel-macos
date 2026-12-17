import Foundation

/// A session working in a repository that isn't one of MindWheel's projects: the paths its tool calls and the user's
/// messages name, the repository they are in, and whether MindWheel should offer to add it.
public enum ForeignFolders {
    /// The absolute paths a tool call works on: a file tool's file or folder, and for a command the folders it
    /// changes to or points git at.
    public static func paths(tool: String, input: [String: Any]) -> [String] {
        var out: [String] = []
        for key in ["file_path", "notebook_path", "path"] {
            if let p = input[key] as? String { out.append(p) }
        }
        if tool == "Bash", let command = input["command"] as? String { out += commandPaths(command) }
        return out.filter(isAbsolute)
    }

    /// `cd <dir>`, `git -C <dir>` and `pushd <dir>` in a shell command.
    public static func commandPaths(_ command: String) -> [String] {
        let words = command.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == ";" || $0 == "&" || $0 == "|" }).map(String.init)
        var out: [String] = []
        for (i, w) in words.enumerated() where i + 1 < words.count {
            if w == "cd" || w == "pushd" || (w == "-C" && i > 0 && words[i - 1] == "git") { out.append(unquote(words[i + 1])) }
        }
        return out
    }

    /// Paths written out in a message: words starting with `~/` or `/` that have at least two parts.
    public static func paths(inText text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace || "\"'`()[]<>,".contains($0) }).map(String.init)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".:;!?")) }
            .filter { ($0.hasPrefix("~/") || $0.hasPrefix("/")) && $0.split(separator: "/").count >= 2 }
    }

    /// The repository holding `path`: the nearest folder up from it with a `.git`, nil when there is none.
    public static func repository(of path: String, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> String? {
        var dir = (KBConfig.expandTilde(path) as NSString).standardizingPath
        let home = (NSHomeDirectory() as NSString).standardizingPath
        while dir.count > 1 {
            if exists(dir + "/.git") { return dir == home ? nil : dir }
            dir = (dir as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// Whether a repository is new to MindWheel: not a project's folder or inside one, not the session's own
    /// folder, not the knowledge base, and not one the user said no to for good.
    public static func isNew(_ repo: String, projectPaths: [String], sessionFolder: String, kbRoot: String, declined: Set<String>) -> Bool {
        let r = standard(repo)
        let inside = { (folder: String) -> Bool in
            let f = standard(KBConfig.expandTilde(folder))
            return f.count > 1 && (r == f || r.hasPrefix(f + "/") || f.hasPrefix(r + "/"))
        }
        if declined.contains(r) { return false }
        if projectPaths.contains(where: inside) { return false }
        return !inside(sessionFolder) && !inside(kbRoot)
    }

    /// A title for a repository from its folder: `shop-app` → `Shop-app`.
    public static func title(_ repo: String) -> String {
        let name = URL(fileURLWithPath: repo).lastPathComponent
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    static func isAbsolute(_ p: String) -> Bool { p.hasPrefix("/") || p.hasPrefix("~/") }

    static func unquote(_ s: String) -> String { s.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }

    static func standard(_ p: String) -> String {
        var s = (KBConfig.expandTilde(p) as NSString).standardizingPath
        while s.count > 1, s.hasSuffix("/") { s.removeLast() }
        return s
    }
}

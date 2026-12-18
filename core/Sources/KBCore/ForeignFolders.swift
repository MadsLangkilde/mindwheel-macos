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
    /// folder, not the knowledge base, and not one the user said no to for good. A copy of a known repository (a
    /// git worktree of it, a `.claude/worktrees` or `.worktrees` folder, or a `<repo>-<number>` copy beside it)
    /// counts as that repository, and a refusal covers every copy of the repository refused.
    public static func isNew(_ repo: String, projectPaths: [String], sessionFolder: String, kbRoot: String, declined: Set<String>) -> Bool {
        let main = mainRepository(of: repo, projectPaths: projectPaths)
        let forms = Set([standard(repo), real(repo), main])
        let inside = { (folder: String) -> Bool in
            let f = real(folder)
            guard f.count > 1 else { return false }
            return forms.contains { r in r == f || r.hasPrefix(f + "/") || f.hasPrefix(r + "/") }
        }
        if !forms.isDisjoint(with: declined.map(standard)) { return false }
        if declined.contains(where: { mainRepository(of: $0, projectPaths: projectPaths) == main }) { return false }
        if projectPaths.contains(where: inside) { return false }
        let session = mainRepository(of: sessionFolder, projectPaths: projectPaths)
        return !inside(sessionFolder) && !inside(session) && !inside(kbRoot)
    }

    /// The repository a folder is a copy of, or the folder itself: what its `.git` file points at for a git worktree,
    /// the folder holding `.claude/worktrees/…` or `.worktrees/…`, and `<parent>/<name>` for `<parent>/<name>-<number>`
    /// when that is a repository or a project's folder. Symbolic links are resolved, so it compares with `real`.
    public static func mainRepository(of path: String, projectPaths: [String] = [],
                                      fileManager fm: FileManager = .default) -> String {
        var p = real(path)
        for _ in 0..<4 {
            let before = p
            for marker in ["/.claude/worktrees/", "/.worktrees/"] {
                if let r = p.range(of: marker) { p = String(p[..<r.lowerBound]) }
            }
            if let main = worktreeMain(p, fileManager: fm) { p = main }
            if let copy = numberedCopyOf(p, projectPaths: projectPaths, fileManager: fm) { p = copy }
            if p == before { break }
        }
        return p
    }

    /// A git worktree's main checkout: its `.git` is a file naming `<main>/.git/worktrees/<name>`, or a git dir
    /// whose `commondir` names the shared one.
    static func worktreeMain(_ folder: String, fileManager fm: FileManager) -> String? {
        guard let text = fm.contents(atPath: folder + "/.git").map({ String(decoding: $0, as: UTF8.self) }),
              text.hasPrefix("gitdir:") else { return nil }
        var gitdir = text.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
        if !gitdir.hasPrefix("/") { gitdir = (folder as NSString).appendingPathComponent(gitdir) }
        gitdir = (gitdir as NSString).standardizingPath
        if let r = gitdir.range(of: "/.git/worktrees/") { return real(String(gitdir[..<r.lowerBound])) }
        if let common = fm.contents(atPath: gitdir + "/commondir").map({ String(decoding: $0, as: UTF8.self) }) {
            var c = common.trimmingCharacters(in: .whitespacesAndNewlines)
            if !c.hasPrefix("/") { c = (gitdir as NSString).appendingPathComponent(c) }
            c = (c as NSString).standardizingPath
            if c.hasSuffix("/.git") { return real(String(c.dropLast(5))) }
        }
        return nil
    }

    /// `<parent>/<name>` for a folder `<parent>/<name>-<number>`, when that is a repository or a project's folder.
    static func numberedCopyOf(_ folder: String, projectPaths: [String], fileManager fm: FileManager) -> String? {
        let name = (folder as NSString).lastPathComponent
        guard let dash = name.lastIndex(of: "-"), dash > name.startIndex else { return nil }
        let number = name[name.index(after: dash)...]
        guard !number.isEmpty, number.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        let original = (folder as NSString).deletingLastPathComponent + "/" + name[..<dash]
        if fm.fileExists(atPath: original + "/.git") || projectPaths.contains(where: { real($0) == original }) { return original }
        return nil
    }

    /// A path with `~` expanded, `.`/`..` and symbolic links resolved, and macOS's `/private` left off, so the same
    /// folder reached two ways (`/tmp` and `/private/tmp`) compares equal.
    public static func real(_ path: String) -> String {
        var s = URL(fileURLWithPath: standard(path)).resolvingSymlinksInPath().path
        for top in ["/private/var/", "/private/tmp/", "/private/etc/"] where s.hasPrefix(top) { s.removeFirst("/private".count) }
        if s == "/private/tmp" || s == "/private/var" { s.removeFirst("/private".count) }
        while s.count > 1, s.hasSuffix("/") { s.removeLast() }
        return s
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

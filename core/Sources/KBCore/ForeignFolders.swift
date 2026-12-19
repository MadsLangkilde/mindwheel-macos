import Foundation

/// A session working in a repository that isn't one of MindWheel's projects: the paths its tool calls and the user's
/// messages name, the repository they are in, and whether MindWheel should offer to add it.
public enum ForeignFolders {
    /// The absolute paths a tool call names: a file tool's file or folder, and for a command the folders it changes
    /// to or points git at.
    public static func paths(tool: String, input: [String: Any]) -> [String] {
        var out: [String] = []
        for key in ["file_path", "notebook_path", "path"] {
            if let p = input[key] as? String { out.append(p) }
        }
        if tool == "Bash", let command = input["command"] as? String { out += commandPaths(command) }
        return out.filter(isAbsolute)
    }

    /// The tools that change files. Reading (Read, Grep, Glob and the like) isn't working in a folder.
    public static let writingTools: Set<String> = ["Edit", "MultiEdit", "Write", "NotebookEdit"]

    /// The absolute paths a tool call works in, not just reads: where a file tool edits or writes, and for a command
    /// that does more than look (git, a build, a write) the folders it changes to, points git at or writes to. Only
    /// these make MindWheel offer to add a folder.
    public static func workPaths(tool: String, input: [String: Any]) -> [String] {
        if writingTools.contains(tool) { return paths(tool: tool, input: input) }
        guard tool == "Bash", let command = input["command"] as? String, !isReadOnly(command) else { return [] }
        return (commandPaths(command) + redirectTargets(command)).filter(isAbsolute)
    }

    /// Commands that only look at files. `sed` counts unless it edits in place; git never counts, whatever it does.
    public static let readingCommands: Set<String> = [
        "cat", "ls", "head", "tail", "grep", "egrep", "fgrep", "rg", "ag", "find", "fd", "wc", "file", "stat", "tree",
        "less", "more", "sed", "awk", "sort", "uniq", "cut", "tr", "diff", "cmp", "cd", "pushd", "popd", "pwd", "echo",
        "printf", "xxd", "hexdump", "od", "strings", "du", "readlink", "realpath", "basename", "dirname", "jq", "nl",
        "column", "which", "type", "true", "test", "[", "md5", "shasum", "sha256sum", "otool", "nm", "lipo",
    ]

    /// Whether a shell command only looks: every command in it is a reading one (`readingCommands`), `sed` doesn't
    /// edit in place, `find` doesn't delete or run anything, and nothing is written to a file.
    public static func isReadOnly(_ command: String) -> Bool {
        guard redirectTargets(command, all: true).allSatisfy({ $0 == "/dev/null" }) else { return false }
        for words in commandWords(command) {
            guard let first = words.first(where: { !$0.contains("=") && !["(", "{", "!"].contains($0) }) else { continue }
            let name = (first as NSString).lastPathComponent
            guard readingCommands.contains(name) else { return false }
            if name == "sed", words.contains(where: { $0.hasPrefix("-i") || $0 == "--in-place" }) { return false }
            if name == "find", words.contains(where: { ["-delete", "-exec", "-execdir", "-ok"].contains($0) }) { return false }
        }
        return true
    }

    /// The simple commands in a shell line, as their words: split at `;`, `&`, `|` and new lines outside quotes
    /// (`2>&1` stays one word).
    static func commandWords(_ command: String) -> [[String]] {
        var commands: [[String]] = [[]]
        var word = ""
        var quote: Character?
        func endWord() {
            if !word.isEmpty { commands[commands.count - 1].append(word) }
            word = ""
        }
        for c in command {
            if let q = quote {
                if c == q { quote = nil } else { word.append(c) }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == " " || c == "\t" {
                endWord()
            } else if c == "&", word.hasSuffix(">") {
                word.append(c)
            } else if c == ";" || c == "&" || c == "|" || c == "\n" {
                endWord()
                if !(commands.last?.isEmpty ?? true) { commands.append([]) }
            } else {
                word.append(c)
            }
        }
        endWord()
        return commands.filter { !$0.isEmpty }
    }

    /// Where a shell line writes with `>` or `>>`: absolute targets only, unless `all`. `2>&1` names no file.
    static func redirectTargets(_ command: String, all: Bool = false) -> [String] {
        var out: [String] = []
        for words in commandWords(command) {
            for (i, w) in words.enumerated() {
                guard let r = w.range(of: ">"), w[..<r.lowerBound].allSatisfy(\.isNumber) else { continue }
                var target = String(w[r.upperBound...])
                if target.hasPrefix(">") { target.removeFirst() }
                if target.isEmpty, i + 1 < words.count { target = words[i + 1] }
                if target.isEmpty || target.hasPrefix("&") { continue }
                if all || isAbsolute(target) { out.append(target) }
            }
        }
        return out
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

    /// Where package managers, builds, caches and temporary files live. Code there is a copy of someone else's (a
    /// Swift package checkout in Xcode's DerivedData, a node module) or scratch, never a project of the user's, so
    /// MindWheel never offers to add a folder there, whatever a session does in it.
    public struct Tooling: Sendable, Equatable {
        /// The user's home folder, for the folders below it.
        public var home: String
        /// Folders for temporary files; tests that make their repositories there leave them out.
        public var temporary: [String]

        /// Below the home folder: `~/Library` (DerivedData, Caches, Application Support…) and package caches.
        public static let homeFolders = ["Library", ".gradle", ".m2", ".cargo/registry", "go/pkg/mod", ".cache", ".npm", ".pub-cache"]
        /// Folders in `~/Library` that hold the user's own synced files (iCloud Drive, OneDrive, Dropbox): not tooling.
        public static let synced = ["Library/Mobile Documents", "Library/CloudStorage"]
        /// Anywhere in a path: dependency checkouts, build output and virtual environments.
        public static let anywhere = ["node_modules", "DerivedData", "Pods", "Carthage/Checkouts", "SourcePackages/checkouts",
                                      ".build", "site-packages", ".venv", "venv"]
        /// `/var` holds `/var/folders`, macOS's per-user temporary folders.
        public static let systemTemporary = ["/tmp", "/private/tmp", "/var", "/private/var"]

        public init(home: String, temporary: [String] = Tooling.systemTemporary) {
            self.home = home
            self.temporary = temporary
        }

        public static var standard: Tooling { Tooling(home: NSHomeDirectory()) }

        public func contains(_ path: String) -> Bool {
            let forms = Set([ForeignFolders.standard(path), real(path)])
            func under(_ root: String) -> Bool { forms.contains { $0 == root || $0.hasPrefix(root + "/") } }
            if temporary.contains(where: under) { return true }
            for h in Set([ForeignFolders.standard(home), real(home)]) {
                if Self.synced.contains(where: { under(h + "/" + $0) }) { return false }
                if Self.homeFolders.contains(where: { under(h + "/" + $0) }) { return true }
            }
            return forms.contains { f in Self.anywhere.contains { (f + "/").contains("/" + $0 + "/") } }
        }
    }

    /// The Xcode project or workspace a DerivedData folder was built from, for any path inside
    /// `…/DerivedData/<Name>-<hash>/`: the `WorkspacePath` in its `info.plist`. Nil elsewhere or when it doesn't say.
    public static func xcodeSource(of path: String, fileManager fm: FileManager = .default) -> String? {
        let parts = standard(path).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let i = parts.lastIndex(of: "DerivedData"), i + 1 < parts.count, !parts[i + 1].isEmpty else { return nil }
        let folder = parts[...(i + 1)].joined(separator: "/")
        guard let data = fm.contents(atPath: folder + "/info.plist"),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let workspace = plist["WorkspacePath"] as? String, workspace.hasPrefix("/") else { return nil }
        return workspace
    }

    /// A folder's name and, briefly, where it is: `("mobile-sdk-ios", "…/checkouts")`, `("shop-app", "~/projects")`.
    public static func shortName(_ path: String, home: String = NSHomeDirectory()) -> (name: String, parent: String) {
        let full = Registry.tildePath(standard(path), home: home)
        let name = (full as NSString).lastPathComponent
        let parent = (full as NSString).deletingLastPathComponent
        if parent.isEmpty { return (name, "/") }
        let parts = parent.split(separator: "/")
        return (name, parts.count <= 2 ? parent : "…/" + parts.last!)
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
    /// when that is a repository or a project's folder, and for anything in Xcode's DerivedData the repository of the
    /// project it was built from (`xcodeSource`). Symbolic links are resolved, so it compares with `real`.
    public static func mainRepository(of path: String, projectPaths: [String] = [],
                                      fileManager fm: FileManager = .default) -> String {
        var p = real(path)
        if let source = xcodeSource(of: p, fileManager: fm) {
            let dir = ["xcodeproj", "xcworkspace"].contains((source as NSString).pathExtension)
                ? (source as NSString).deletingLastPathComponent : source
            p = real(repository(of: dir, exists: { fm.fileExists(atPath: $0) }) ?? dir)
        }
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

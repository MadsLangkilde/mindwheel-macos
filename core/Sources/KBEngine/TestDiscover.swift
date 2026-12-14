import Foundation
import KBCore

/// Finds what a project works on beyond its own repositories (`TestDiscovery`), so testing can be offered for
/// whatever it involves: the folders its sessions work in, and the paths its instructions and skills name.
extension TestRunner {
    /// Looks again when the folders changed since the last look; `done` runs once it knows.
    public func discover(_ scope: String, force: Bool = false, done: (@MainActor () -> Void)? = nil) {
        let repos = ScopeRepositories.of(scope, in: engine.index).work.compactMap(\.checkout)
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let instructions = Self.instructions(repos)
        let candidates = self.candidates(scope, repos: repos, instructions: instructions, home: home)
        let fingerprint = TestDiscovery.fingerprint(candidates)
        if !force, center.store[scope].discovery?.fingerprint == fingerprint {
            done?()
            return
        }
        guard !candidates.isEmpty else {
            center.edit(scope) { $0.discovery = TestDiscovery.Result(summary: "", targets: [], fingerprint: fingerprint) }
            done?()
            return
        }
        func found(_ result: TestDiscovery.Result) {
            center.edit(scope) { $0.discovery = result }
            detectTargets(scope)
            done?()
        }
        guard engine.claudeExecutable != nil else { return found(TestDiscovery.fallback(candidates, fingerprint: fingerprint)) }
        guard discovering.insert(scope).inserted else { return }
        let title = engine.index.project(scope)?.title ?? scope
        let prompt = TestDiscovery.prompt(project: title, repos: repos.map(\.path), instructions: instructions, candidates: candidates)
        Task { @MainActor [weak self] in
            let reply = await self?.engine.claudeOnce(prompt, system: TestDiscovery.system)
            guard let self else { return }
            discovering.remove(scope)
            found(reply.flatMap { TestDiscovery.parse($0, candidates: candidates, fingerprint: fingerprint) }
                  ?? TestDiscovery.fallback(candidates, fingerprint: fingerprint))
        }
    }

    /// Targets in the folders discovery found, detected there; one of the found type when the scan saw nothing.
    func discoveredTargets(_ scope: String) -> [TestTarget] {
        guard let d = center.store[scope].discovery else { return [] }
        var out: [TestTarget] = []
        for f in d.targets {
            let url = URL(fileURLWithPath: f.path)
            let listing = RepoListing.scan(url)
            let title = url.lastPathComponent
            let detected = ProjectDetector.detect(listing).filter { $0.type == f.type || f.type == .unknown }
            if detected.isEmpty {
                let t = TestTarget(id: TestTarget.stableID(repo: f.path, path: "", type: f.type), type: f.type, repo: f.path, path: "", title: f.title)
                out.append(t)
            } else {
                for d in detected {
                    var t = TestTarget(d, repo: f.path, repoTitle: title)
                    if d.partOf == nil, d.path.isEmpty { t.title = f.title }
                    center.listings[t.id] = listing
                    out.append(t)
                }
            }
        }
        return out
    }

    /// The folders: the repositories' own (when the scan recognises something there), where its sessions worked
    /// (worktrees as their repository), and existing paths its instructions name.
    func candidates(_ scope: String, repos: [URL], instructions: String, home: String) -> [TestDiscovery.Candidate] {
        let fm = FileManager.default
        func isRepo(_ p: String) -> Bool { fm.fileExists(atPath: p + "/.git") }
        func isDir(_ p: String) -> Bool {
            var d: ObjCBool = false
            return fm.fileExists(atPath: p, isDirectory: &d) && d.boolValue
        }
        let kb = engine.rootURL.standardizedFileURL.path
        var seen = Set<String>()
        var out: [TestDiscovery.Candidate] = []
        func add(_ raw: String, _ why: String) {
            let path = Self.mainCheckout(TestDiscovery.repoRoot((raw as NSString).standardizingPath, isRepo: isRepo))
            guard isDir(path), path != home, path != "/", !path.hasPrefix(kb), seen.insert(path).inserted else { return }
            let found = ProjectDetector.detect(RepoListing.scan(URL(fileURLWithPath: path))).filter { $0.partOf == nil }.map(\.type)
            out.append(.init(path: path, found: Array(Set(found)).sorted { $0.rawValue < $1.rawValue }, why: why))
        }
        for r in repos { add(r.path, "its own repository") }
        for s in engine.sessions.list where s.project == scope && !s.isIncognito {
            add(s.workingDirectory.path, "a session worked here")
        }
        for r in repos {
            for p in TestDiscovery.paths(in: instructions, base: r.path, home: home) where isDir(p) { add(p, "its instructions name it") }
        }
        return out
    }

    /// A worktree's main checkout: its `.git` file names `<main>/.git/worktrees/<name>`.
    static func mainCheckout(_ path: String) -> String {
        guard let text = try? String(contentsOfFile: path + "/.git", encoding: .utf8), text.hasPrefix("gitdir:") else { return path }
        let gitdir = text.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let r = gitdir.range(of: "/.git/worktrees/") else { return path }
        return String(gitdir[..<r.lowerBound])
    }

    /// The start of the repositories' instructions, skills and commands.
    static func instructions(_ repos: [URL]) -> String {
        let fm = FileManager.default
        var parts: [String] = []
        func read(_ url: URL, _ limit: Int) {
            guard let t = try? String(contentsOf: url, encoding: .utf8), !t.isEmpty else { return }
            parts.append("## \(url.path)\n" + String(t.prefix(limit)))
        }
        for r in repos {
            for name in ["CLAUDE.md", "AGENTS.md", "README.md"] { read(r.appendingPathComponent(name), 2500) }
            let skills = r.appendingPathComponent(".claude/skills")
            for d in ((try? fm.contentsOfDirectory(atPath: skills.path)) ?? []).sorted().prefix(8) {
                read(skills.appendingPathComponent(d).appendingPathComponent("SKILL.md"), 1500)
            }
            let commands = r.appendingPathComponent(".claude/commands")
            for f in ((try? fm.contentsOfDirectory(atPath: commands.path)) ?? []).sorted().prefix(8) where f.hasSuffix(".md") {
                read(commands.appendingPathComponent(f), 800)
            }
        }
        return String(parts.joined(separator: "\n\n").prefix(12000))
    }
}

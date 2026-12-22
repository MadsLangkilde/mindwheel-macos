import Foundation
import KBCore

/// A session working in a repository that isn't a project in MindWheel (editing, writing, or running git or a build
/// there; reading isn't working: `ForeignFolders.workPaths`): when the user's own messages ask for work there
/// (`FolderIntent`), it offers to add it, as a project of its own and, when a scope is chosen, shown in that scope
/// too. Dependency, build, cache and temporary folders are never offered.
extension SessionHub {
    public static let foldersDeclinedKey = "foreignFoldersDeclined"

    func noteFolders(_ paths: [String], in s: WorkSession) {
        guard s.foreignFolder == nil, s.role != .overseer, s.background == nil, !paths.isEmpty else { return }
        let declined = Set(defaults.stringArray(forKey: Self.foldersDeclinedKey) ?? [])
        let projectPaths = engine.index.projects.flatMap(\.paths)
        for p in paths where !toolingFolders.contains(p) {
            // A worktree or numbered copy is its repository: one question, and one answer, for all of them.
            guard let found = ForeignFolders.repository(of: p), !toolingFolders.contains(found) else { continue }
            let repo = ForeignFolders.mainRepository(of: found, projectPaths: projectPaths)
            guard !s.foldersSeen.contains(repo) else { continue }
            s.foldersSeen.insert(repo)
            guard ForeignFolders.isNew(found, projectPaths: projectPaths, sessionFolder: s.workingDirectory.path,
                                       kbRoot: engine.rootURL.path, declined: declined) else { continue }
            s.folderCandidates.append(repo == ForeignFolders.real(found) ? found : repo)
            s.folderCheckedAt = 0
        }
        checkFolderIntent(s)
    }

    /// Asks whether the user's messages want work in a repository the session went into; only then is it offered.
    /// One that wasn't asked for is looked at again after the user's next message.
    func checkFolderIntent(_ s: WorkSession) {
        guard s.foreignFolder == nil, let checked = s.folderCheckedAt, let repo = s.folderCandidates.first else { return }
        let said = s.chat.items.filter { $0.role == .user && ChatSender.isTheUser($0.from) && !$0.text.hasPrefix("[From ") }
            .map(\.text)
        guard said.count > checked else { return }
        if let judge = folderIntentJudge {
            s.folderCheckedAt = said.count
            if judge(repo, said) { offerFolder(repo, in: s) }
            return
        }
        guard engine.claudeExecutable != nil else { return }
        s.folderCheckedAt = nil
        Task { [weak self, weak s] in
            guard let self else { return }
            let reply = await engine.claudeOnce(FolderIntent.prompt(repo: repo, title: ForeignFolders.title(repo), userMessages: said),
                                                system: FolderIntent.system, model: engine.model(for: .background), timeout: 60)
            guard let s else { return }
            s.folderCheckedAt = said.count
            if FolderIntent.isYes(reply) { offerFolder(repo, in: s) }
        }
    }

    private func offerFolder(_ repo: String, in s: WorkSession) {
        guard s.foreignFolder == nil else { return }
        s.folderCandidates.removeAll { $0 == repo }
        s.foreignFolder = repo
        crewChanged()
        remoteChanged(s)
    }

    /// The user's answer to the offer. `add`: as a project, in the group of `includeIn` (else of the session's
    /// scope), and shown in `includeIn` too when that is a scope of its own. `never`: not offered again for it or
    /// any worktree or copy of it (the offer names the main checkout already).
    public func answerFolder(in s: WorkSession, add: Bool, includeIn: String? = nil, never: Bool = false) async throws {
        guard let repo = s.foreignFolder else { return }
        s.foreignFolder = nil
        remoteChanged(s)
        if never {
            defaults.set(Array(Set((defaults.stringArray(forKey: Self.foldersDeclinedKey) ?? []) + [repo])).sorted(),
                         forKey: Self.foldersDeclinedKey)
        }
        guard add else { return }
        let index = engine.index
        let group = (includeIn ?? s.project).flatMap { index.project($0)?.group }
        do {
            let id = try await engine.addRepositoryAsProject(repo, group: group, includeIn: includeIn)
            s.chat.note("Added \(Registry.tildePath(repo, home: NSHomeDirectory())) to MindWheel as “\(engine.index.project(id)?.title ?? id)”"
                        + (includeIn.map { " in \(engine.index.project($0)?.title ?? $0)" } ?? "") + ".")
        } catch {
            s.foreignFolder = repo
            throw error
        }
    }
}

extension MindWheelEngine {
    /// Adds a repository as a project (a scope with its path) in `group`, else the first group, and shows it in
    /// `includeIn` too when that is a scope of its own (not a group's project-wide one, which shows it already).
    /// Returns its scope id; a repository already in a scope returns that one.
    @discardableResult
    public func addRepositoryAsProject(_ repo: String, group: String?, includeIn: String? = nil) async throws -> String {
        var r = (try? Registry.load(registryURL)) ?? Registry()
        let g = group.flatMap { g in r.projects.contains { $0.id == g } ? g : nil } ?? r.projects.first?.id
            ?? r.addProject(title: "Projects")
        let id = r.addRepository(path: repo, title: ForeignFolders.title(repo), project: g)
        if let scope = includeIn, scope != id, let i = r.scopes.firstIndex(where: { $0.id == scope }), !r.scopes[i].wide,
           !r.scopes[i].includes.contains(id) {
            r.scopes[i].includes.append(id)
        }
        try r.save(root: rootURL)
        reload()
        projectsChanged()
        return id
    }
}

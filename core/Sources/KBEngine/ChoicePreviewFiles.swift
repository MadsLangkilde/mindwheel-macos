import Foundation
import KBCore

/// A reply's previews, copied out of the session's folders into one folder of their own beside the test builds, so
/// `preview.get` serves them to the phones and other Macs and the Mac shows them the same way: `index.html` is the
/// slideshow, each option a `slideN` file (an image) or folder (a page and what it loads).
extension MindWheelEngine {
    static let previewFileLimit = 15 * 1024 * 1024
    static let previewFolderLimit = 60 * 1024 * 1024

    /// The previews of one transcript item, prepared on first use: their folder id and titles. Nil when the item has
    /// none.
    public func choicePreviews(_ s: WorkSession, _ item: ClaudeChat.Item) -> (id: String, titles: [String])? {
        guard item.role == .assistant else { return nil }
        let list = item.text.contains("```preview") ? ChoicePreview.all(in: item.text) : linkedPreviews(s, item.text)
        guard !list.isEmpty else { return nil }
        let id = ChoicePreview.folderID(session: s.id, item: item.id.uuidString)
        let folder = previewFolder(id)
        if !FileManager.default.fileExists(atPath: folder.appendingPathComponent("index.html").path) {
            writePreviews(list, into: folder, base: s.workingDirectory)
        }
        return (id, list.map(\.title))
    }

    /// A factory question's things to look at: the images and pages its text links to or names, in the asking
    /// session's folders.
    public func questionPreviews(_ q: FactoryQuestion) -> (id: String, titles: [String])? {
        guard let s = sessions.session(q.sessionID) else { return nil }
        let list = q.text.contains("```preview") ? ChoicePreview.all(in: q.text) : linkedPreviews(s, q.text, asked: true)
        guard !list.isEmpty else { return nil }
        let id = ChoicePreview.folderID(session: s.id, item: q.id.uuidString)
        let folder = previewFolder(id)
        if !FileManager.default.fileExists(atPath: folder.appendingPathComponent("index.html").path) {
            writePreviews(list, into: folder, base: s.workingDirectory)
        }
        return (id, list.map(\.title))
    }

    /// The images and pages a question links to that exist, when it has no ```previews block: shown the same way.
    public func linkedPreviews(_ s: WorkSession, _ text: String, asked: Bool = false) -> [ChoicePreview] {
        let lower = text.lowercased()
        guard ChoicePreview.imageTypes.union(ChoicePreview.pageTypes).contains(where: { lower.contains("." + $0) }),
              asked || OpenQuestion.waitsOnUser(text) || OpenQuestion.of(text) != nil else { return [] }
        // A relative path may be in the session's own copy of the code (a worktree) rather than where it started.
        let bases = [s.workingDirectory] + s.folders.map { URL(fileURLWithPath: $0) }
        return ChoicePreview.linked(in: text).compactMap { p in
            for base in bases {
                let url = resolve(p.path, base: base)
                if Self.fileSize(url).map({ $0 > 0 }) ?? false { return ChoicePreview(title: p.title, path: url.path) }
            }
            return nil
        }
    }

    /// Where a preview folder lives: `preview.get {delivery: id}` serves from here.
    public func previewFolder(_ id: String) -> URL { tests.center.root.appendingPathComponent(id) }

    private func writePreviews(_ list: [ChoicePreview], into folder: URL, base: URL) {
        let fm = FileManager.default
        try? fm.removeItem(at: folder)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var budget = Self.previewFolderLimit
        var slides: [ChoicePreview.Slide] = []
        for (n, p) in list.enumerated() {
            let source = resolve(p.path, base: base)
            let name = source.lastPathComponent
            guard let kind = p.kind else {
                slides.append(.init(title: p.title, src: nil, kind: .image, missing: "\(name) isn't an image or a web page."))
                continue
            }
            guard let size = Self.fileSize(source), size <= min(Self.previewFileLimit, budget) else {
                slides.append(.init(title: p.title, src: nil, kind: kind, missing: "Couldn't find \(name), or it's too big to show."))
                continue
            }
            budget -= size
            switch kind {
            case .image:
                let file = "slide\(n + 1).\(source.pathExtension.lowercased())"
                guard (try? fm.copyItem(at: source, to: folder.appendingPathComponent(file))) != nil else {
                    slides.append(.init(title: p.title, src: nil, kind: kind, missing: "Couldn't copy \(name)."))
                    continue
                }
                slides.append(.init(title: p.title, src: file, kind: .image))
            case .page:
                let dir = folder.appendingPathComponent("slide\(n + 1)")
                try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
                guard (try? fm.copyItem(at: source, to: dir.appendingPathComponent("index.html"))) != nil else {
                    slides.append(.init(title: p.title, src: nil, kind: kind, missing: "Couldn't copy \(name)."))
                    continue
                }
                let html = (try? String(contentsOf: source, encoding: .utf8)) ?? ""
                for asset in ChoicePreview.pageAssets(html) {
                    let from = source.deletingLastPathComponent().appendingPathComponent(asset).standardizedFileURL
                    guard from.path.hasPrefix(source.deletingLastPathComponent().standardizedFileURL.path + "/"),
                          let size = Self.fileSize(from), size <= budget else { continue }
                    budget -= size
                    let to = dir.appendingPathComponent(asset)
                    try? fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? fm.copyItem(at: from, to: to)
                }
                slides.append(.init(title: p.title, src: "slide\(n + 1)/index.html", kind: .page))
            }
        }
        try? ChoicePreview.slideshow(slides).write(to: folder.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
    }

    /// A path as the session wrote it: absolute, from home (`~`), or relative to the session's folder.
    private func resolve(_ path: String, base: URL) -> URL {
        let expanded = KBConfig.expandTilde(path)
        let url = expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : base.appendingPathComponent(expanded)
        return url.standardizedFileURL.resolvingSymlinksInPath()
    }

    /// In a hidden folder (`.git`, `.ssh`…). Worktrees under `.claude/worktrees` or `.worktrees` are the sessions' own
    /// copies of the code, not hidden.
    nonisolated static func hidden(_ components: [String]) -> Bool {
        for (i, c) in components.enumerated() where c.hasPrefix(".") && c.count > 1 {
            if c == ".worktrees" { continue }
            if c == ".claude", i + 1 < components.count, components[i + 1] == "worktrees" { continue }
            return true
        }
        return false
    }

    /// The size of a regular file outside hidden folders, else nil.
    static func fileSize(_ url: URL) -> Int? {
        guard !hidden(url.pathComponents),
              let a = try? FileManager.default.attributesOfItem(atPath: url.path),
              a[.type] as? FileAttributeType == .typeRegular else { return nil }
        return a[.size] as? Int
    }
}

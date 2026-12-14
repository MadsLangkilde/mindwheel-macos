import Foundation
import KBCore

/// Tasks made straight from a short form instead of through a session: one work item per title in the project's
/// tracker, assigned to the user, and optionally queued in a factory (`Factory.queued`) that takes them first.
extension MindWheelEngine {
    public struct QuickWork: Sendable {
        public var created: [(number: Int?, title: String)] = []
        public var failed: [(title: String, error: String)] = []
        public var queuedIn: String?
        public var started = false

        public var json: JSONValue {
            var o: [String: JSONValue] = [
                "created": .array(created.map { c in
                    var i: [String: JSONValue] = ["title": .string(c.title)]
                    if let n = c.number { i["id"] = .number(Double(n)) }
                    return .object(i)
                }),
                "failed": .array(failed.map { ["title": .string($0.title), "error": .string($0.error)] }),
                "started": .bool(started),
                "text": .string(text),
            ]
            if let q = queuedIn { o["queuedIn"] = .string(q) }
            return .object(o)
        }

        /// What happened, in a sentence or two to show.
        public var text: String {
            var parts: [String] = []
            if !created.isEmpty {
                let numbers = created.compactMap(\.number).map { "#\($0)" }
                parts.append("Created \(ActionText.count(created.count, "task"))" + (numbers.isEmpty ? "" : " (\(numbers.joined(separator: ", ")))")
                              + (queuedIn.map { ", queued in \($0)" } ?? "") + (started ? ", and started it" : "") + ".")
            }
            if !failed.isEmpty {
                parts.append("Couldn't create " + ActionText.list(failed.map { "“\($0.title)”" }) + ": \(failed[0].error)")
            }
            return parts.joined(separator: " ")
        }
    }

    /// Titles from a form: each non-empty line is a task, list markers dropped.
    nonisolated public static func quickTitles(_ text: String) -> [String] {
        text.components(separatedBy: .newlines).map { line in
            var t = line.trimmingCharacters(in: .whitespaces)
            for marker in ["- [ ] ", "- ", "* ", "• "] where t.hasPrefix(marker) { t = String(t.dropFirst(marker.count)) }
            if let r = t.range(of: #"^\d+[.)]\s+"#, options: .regularExpression) { t.removeSubrange(r) }
            return t.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
    }

    /// The work item number in `kb backlog create`'s output ("created 123 <url>").
    nonisolated public static func createdNumber(_ output: String) -> Int? {
        for pattern in [#"created\s+#?(\d+)"#, #"#(\d+)"#] {
            if let r = output.range(of: pattern, options: .regularExpression) {
                let digits = output[r].filter(\.isNumber)
                if let n = Int(digits) { return n }
            }
        }
        return nil
    }

    /// Creates one work item in `scope`'s tracker, assigned to the user; its number when the tracker said it.
    public func createWorkItem(scope: String, title: String, kind: String = "pbi", description: String? = nil,
                               sprint: String = "none", assignToMe: Bool = true) async throws -> Int? {
        var args = ["new", "backlog", "--project", scope, "--cross-project", "--title", title, "--type", kind == "bug" ? "bug" : "pbi"]
        if assignToMe { args += ["--field", "assignee=me"] }
        let body = description?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let body, !body.isEmpty { args.append("--body-stdin") }
        let out = try await cli.run(args, stdin: body?.isEmpty == false ? body : nil)
        let entry = Self.newEntryID(out)
        guard !entry.isEmpty else { throw ActionError("Couldn't write the backlog entry.") }
        let posted = try await cli.run(["backlog", "create", entry, "--sprint", sprint, "--yes"])
        return Self.createdNumber(posted)
    }

    /// Creates the tasks one by one; `factory` queues the ones made there, and `start` starts it when it isn't running.
    public func createQuickWork(scope: String, titles: [String], kind: String, description: String?, sprint: String,
                                factory fid: String?, start: Bool) async -> QuickWork {
        var r = QuickWork()
        for title in titles {
            do {
                let n = try await createWorkItem(scope: scope, title: title, kind: kind,
                                                 description: titles.count == 1 ? description : nil, sprint: sprint)
                r.created.append((n, title))
            } catch {
                r.failed.append((title, error.localizedDescription))
            }
        }
        reload()
        if !r.created.isEmpty { onTrackerChanged?() }
        if let fid, let f = factories.factory(fid) {
            let numbers = r.created.compactMap(\.number)
            if !numbers.isEmpty {
                factories.queue(fid, numbers)
                r.queuedIn = f.name
            }
            if start, !numbers.isEmpty, factories.factory(fid)?.run?.takesNewWork != true, f.rules.problems.isEmpty {
                if f.run?.isPaused == true { factories.resume(fid) } else { factories.start(fid) }
                r.started = true
            }
        }
        return r
    }

    func registerQuickWork() {
        methods.register("work.create") { [unowned self] _, p in
            let scope = try scopeParam(p)
            var titles = p["titles"]?.strings ?? []
            if titles.isEmpty, let text = p["text"]?.string { titles = Self.quickTitles(text) }
            if titles.isEmpty, let t = p["title"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { titles = [t] }
            guard !titles.isEmpty else { throw RemoteError.badParams("title, titles or text") }
            let fid = p["factory"]?.string.flatMap { $0.isEmpty ? nil : $0 }
            if let fid, factories.factory(fid) == nil { throw RemoteError.badParams("factory") }
            let sprint = p["sprint"]?.string ?? (fid != nil ? "current" : "none")
            let r = await createQuickWork(scope: scope, titles: titles, kind: p["kind"]?.string ?? "pbi",
                                          description: p["description"]?.string, sprint: sprint,
                                          factory: fid, start: p["start"]?.bool == true)
            return r.json
        }

        actions.register("factory.queue") { [unowned self] p in
            let f = try factories.param(p)
            let items: [Int] = switch p["work_items"] {
            case .array(let a)?: a.compactMap { $0.int ?? $0.string.flatMap { Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "# "))) } }
            case .string(let s)?: s.split { ", ".contains($0) }.compactMap { Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "#"))) }
            case .number(let n)?: [Int(n)]
            default: []
            }
            guard !items.isEmpty else { throw ActionError("Which work items?") }
            if p["remove"]?.bool == true {
                factories.unqueue(f.id, items)
                return ActionResult("Took \(ActionText.list(items.map { "#\($0)" })) out of \(f.name)'s queue.")
            }
            factories.queue(f.id, items)
            let running = factories.factory(f.id)?.run?.takesNewWork == true
            return ActionResult("Queued \(ActionText.list(items.map { "#\($0)" })) in \(f.name)" + (running ? "; it takes them next." : "; it takes them first once it runs."))
        }
    }
}

extension FactoryLoop {
    /// Puts work items at the end of the factory's queue.
    public func queue(_ id: String, _ items: [Int]) {
        change(id) { f in
            f.queue(items)
            f.run?.log("Queued " + ActionText.list(items.map { "#\($0)" }) + ".")
        }
        tick()
    }

    public func unqueue(_ id: String, _ items: [Int]) {
        change(id) { $0.queued.removeAll { items.contains($0) } }
    }
}

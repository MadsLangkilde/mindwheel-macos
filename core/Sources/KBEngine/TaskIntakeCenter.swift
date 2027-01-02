import Foundation
import KBCore
import Observation

/// Makes the tasks handed over (`TaskIntake`) in the background, one at a time in the order they came. Each shows on
/// its factory's board as being prepared until it is made, and in Up next the moment it is.
@MainActor
@Observable
public final class TaskIntakeCenter {
    /// Oldest first: those under way, those with something that failed (until the user has seen to it), and the ones
    /// done lately, so a hand-over sent again isn't made twice.
    public private(set) var list: [TaskIntake] = []

    @ObservationIgnored unowned let engine: MindWheelEngine
    /// Makes one work item; its number when the tracker said it. Tests give their own.
    @ObservationIgnored public lazy var make: (TaskIntake, TaskIntake.Item) async throws -> Int? = { [unowned engine] t, item in
        try await engine.createWorkItem(scope: t.scope, title: item.title, kind: t.kind,
                                        description: t.items.count == 1 ? t.description : nil, sprint: t.sprint)
    }
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var worker: Task<Void, Never>?

    static let keepDone: TimeInterval = 86_400
    static let keepFailed: TimeInterval = 7 * 86_400

    init(engine: MindWheelEngine) { self.engine = engine }

    private var storeURL: URL { engine.dataFile("task-intake.json") }

    /// Reads what an earlier run of MindWheel left.
    public func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        if let data = try? Data(contentsOf: storeURL), let saved = try? JSONDecoder().decode([TaskIntake].self, from: data) { list = saved }
        for i in list.indices { list[i].recover() }
        prune()
        work()
    }

    /// On the crew tick: goes on with what was left. What the desk took in waits until the projects are known.
    func tick() {
        loadIfNeeded()
        guard !drained, !engine.index.projects.isEmpty else { return }
        drained = true
        for params in engine.remote.desk.spool?.waiting() ?? [] { _ = try? accept(params) }
    }
    @ObservationIgnored private var drained = false

    private func save() {
        try? FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(list) { try? data.write(to: storeURL, options: .atomic) }
    }

    private func prune(now: Date = Date()) {
        list.removeAll { t in
            guard t.isFinished, let at = t.finished else { return false }
            return now.timeIntervalSince(at) > (t.failed.isEmpty ? Self.keepDone : Self.keepFailed)
        }
    }

    public func intake(_ id: String) -> TaskIntake? {
        loadIfNeeded()
        return list.first { $0.id == id }
    }

    /// What a factory's board shows: its hand-overs with tasks on their way or failed.
    public func shown(factory id: String) -> [TaskIntake] { list.filter { $0.factory == id && !($0.isFinished && $0.failed.isEmpty) } }

    public func preparingCount(factory id: String) -> Int { shown(factory: id).reduce(0) { $0 + $1.preparing.count } }

    /// `work.create` with `accept`: keeps the tasks and returns at once. One that can't be done at all is kept as
    /// failed, since its sender may have been told already that it was taken in.
    @discardableResult
    public func accept(_ p: JSONValue) throws -> TaskIntake {
        let id = p["request"]?.string ?? UUID().uuidString.lowercased()
        guard TaskIntake.isValid(id: id) else { throw RemoteError.badParams("request") }
        defer { engine.remote.desk.spool?.remove(id) }
        if let known = intake(id) { return known }
        let titles = MindWheelEngine.titles(p)
        guard !titles.isEmpty else { throw RemoteError.badParams("title, titles or text") }
        guard titles.count <= TaskIntake.maxTitles else { throw RemoteError.badParams("At most \(TaskIntake.maxTitles) tasks at once.") }
        engine.factories.loadIfNeeded()
        let fid = p["factory"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        var problem = fid != nil && engine.factories.factory(fid) == nil ? "That factory is gone." : nil
        var scope = p["scope"]?.string ?? ""
        do { scope = try engine.scopeParam(p) } catch { problem = problem ?? error.localizedDescription }
        var t = TaskIntake(id: id, scope: scope, titles: titles, kind: p["kind"]?.string == "bug" ? "bug" : "pbi",
                           description: p["description"]?.string, sprint: p["sprint"]?.string ?? (fid != nil ? "current" : "none"),
                           factory: fid, start: p["start"]?.bool == true)
        if let problem {
            for i in t.items.indices {
                t.items[i].state = .failed
                t.items[i].error = problem
            }
        }
        add(t)
        return t
    }

    public func add(_ t: TaskIntake) {
        loadIfNeeded()
        guard !list.contains(where: { $0.id == t.id }) else { return }
        list.append(t)
        save()
        changed(t)
        if t.isFinished { finish(t.id) } else { work() }
    }

    /// Tries the failed ones again.
    public func retry(_ id: String) -> Bool {
        loadIfNeeded()
        guard let i = list.firstIndex(where: { $0.id == id }), list[i].retry() else { return false }
        save()
        changed(list[i])
        work()
        return true
    }

    /// The user has seen what failed: it leaves the board.
    public func dismiss(_ id: String) -> Bool {
        loadIfNeeded()
        guard let i = list.firstIndex(where: { $0.id == id }), list[i].isFinished else { return false }
        let t = list.remove(at: i)
        save()
        changed(t)
        return true
    }

    /// Waits until nothing is left to make: for tests, and callers that tell what came of it.
    public func settled() async { while let w = worker { await w.value } }

    private func work() {
        guard worker == nil, list.contains(where: { !$0.isFinished }) else { return }
        // Holds the engine until the last one is made: what makes them needs it.
        worker = Task { @MainActor [weak self, engine] in
            defer { withExtendedLifetime(engine) {} }
            while let self, let t = self.list.first(where: { !$0.isFinished }),
                  let i = t.items.firstIndex(where: { $0.state == .waiting }) {
                await self.makeOne(t.id, i)
                if self.intake(t.id)?.isFinished == true { self.finish(t.id) }
            }
            self?.worker = nil
        }
    }

    private func edit(_ id: String, _ change: (inout TaskIntake) -> Void) {
        guard let i = list.firstIndex(where: { $0.id == id }) else { return }
        change(&list[i])
        save()
    }

    private func makeOne(_ id: String, _ i: Int) async {
        edit(id) { $0.items[i].state = .making }
        guard let t = intake(id) else { return }
        do {
            let number = try await make(t, t.items[i])
            edit(id) { t in
                t.items[i].state = .created
                t.items[i].number = number
            }
            if let number { engine.made(number, title: t.items[i].title, kind: t.kind, scope: t.scope, factory: t.factory, start: t.start) }
        } catch {
            edit(id) { t in
                t.items[i].state = .failed
                t.items[i].error = error.localizedDescription
            }
        }
        if let t = intake(id) { changed(t) }
    }

    private func finish(_ id: String) {
        edit(id) { $0.finished = Date() }
        guard let t = intake(id) else { return }
        prune()
        if !t.created.isEmpty {
            engine.reload()
            engine.onTrackerChanged?()
        }
        let name = t.factory.flatMap { engine.factories.factory($0)?.name }
        let numbers = t.created.compactMap(\.number)
        if let fid = t.factory, !numbers.isEmpty { engine.factories.note(fid, "Queued " + ActionText.list(numbers.map { "#\($0)" }) + ".") }
        engine.report(t.resultText(factory: name), error: !t.failed.isEmpty)
        engine.remote.broadcast("work.finished", json(t))
    }

    /// Boards that show it load again.
    private func changed(_ t: TaskIntake) {
        if let fid = t.factory { engine.factories.announce(fid) }
    }

    // MARK: JSON

    /// A hand-over as `work.status` and `work.finished` give it.
    public func json(_ t: TaskIntake) -> JSONValue {
        let name = t.factory.flatMap { engine.factories.factory($0)?.name }
        var o: [String: JSONValue] = [
            "request": .string(t.id), "count": .number(Double(t.items.count)), "preparing": .number(Double(t.preparing.count)),
            "finished": .bool(t.isFinished), "text": .string(t.isFinished ? t.resultText(factory: name) : TaskIntake.acceptedText(t.items.count)),
            "created": .array(t.created.map { i in
                var c: [String: JSONValue] = ["title": .string(i.title)]
                if let n = i.number { c["id"] = .number(Double(n)) }
                return .object(c)
            }),
            "failed": .array(t.failed.map { ["title": .string($0.title), "error": .string($0.error ?? "")] }),
        ]
        if let f = t.factory { o["factory"] = .string(f) }
        if let name { o["factoryName"] = .string(name) }
        return .object(o)
    }

    /// `factory.board`'s `preparing`: the tasks on their way, and those that couldn't be made; nil when there are none.
    public func boardJSON(factory id: String) -> JSONValue? {
        let all = shown(factory: id)
        guard !all.isEmpty else { return nil }
        let waiting = all.flatMap { t in t.preparing.map { (t.id, $0) } }
        let failed = all.flatMap { t in t.failed.map { (t.id, $0) } }
        var o: [String: JSONValue] = [
            "count": .number(Double(waiting.count)),
            "items": .array(waiting.map { ["request": .string($0.0), "title": .string($0.1.title), "making": .bool($0.1.state == .making)] }),
            "failed": .array(failed.map { ["request": .string($0.0), "title": .string($0.1.title), "error": .string($0.1.error ?? "")] }),
        ]
        if let text = TaskIntake.preparingText(waiting.count) { o["text"] = .string(text) }
        return .object(o)
    }
}

/// Where the desk keeps the tasks it took in until MindWheel has them: one file each, named by the hand-over's id.
/// Safe from any thread.
public struct TaskSpool: Sendable {
    public let folder: URL

    public init(folder: URL) { self.folder = folder }

    private func file(_ id: String) -> URL { folder.appendingPathComponent(id + ".json") }

    /// Keeps `work.create`'s params; false when it couldn't (an id that can't name a file, a full disk).
    func keep(_ id: String, _ params: JSONValue) -> Bool {
        guard TaskIntake.isValid(id: id), let data = try? JSONEncoder().encode(params) else { return false }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file(id), options: .atomic)
            return true
        } catch { return false }
    }

    func remove(_ id: String) {
        guard TaskIntake.isValid(id: id) else { return }
        try? FileManager.default.removeItem(at: file(id))
    }

    func waiting() -> [JSONValue] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { try? JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: $0)) }
    }
}

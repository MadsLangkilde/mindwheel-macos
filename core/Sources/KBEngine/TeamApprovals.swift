import Foundation
import KBCore

/// Tasks other people add to this MindWheel's factories (docs/teams.md): straight in, as a request that waits for the
/// owner or an admin, or not at all, as each factory says for the person's role. Everything is decided here, on the
/// MindWheel that runs the factory, from who the connection proved to be; nothing a client says about itself counts.
extension NetworkCenter {
    /// How `g` may add tasks to `f`.
    public func adding(_ g: NetworkGuest, _ f: Factory) -> TaskAdding {
        TeamAccess.adding(g, permissions: permissions(g, f), sharing: f.sharing)
    }

    public var pendingTaskRequests: [TaskRequest] { taskRequests.pending }

    func saveTaskRequests() { taskRequests.save(taskRequestsURL) }

    static func remoteError(_ r: TaskRequests.Refusal) -> RemoteError { RemoteError(code: r.code.rawValue, message: r.message) }

    /// The scope new tasks go in: the one asked for when it is one of the factory's, else the factory's first.
    func scope(for f: Factory, _ asked: String?) throws -> String {
        if let asked, !asked.isEmpty {
            guard f.rules.scopes.contains(asked) else { throw RemoteError.badParams("scope: \(f.name) doesn't work in that scope.") }
            return asked
        }
        guard let first = f.rules.scopes.first else { throw RemoteError.badParams("\(f.name) has no scope to add tasks in.") }
        return first
    }

    private func requester(_ g: NetworkGuest, _ client: RemoteClient) -> TaskRequest.Person {
        .init(keyID: g.keyID, name: g.name, email: g.email, device: client.guestDevice, role: g.role)
    }

    // MARK: Asking

    /// `work.create` from a guest: new tasks in one of the factories shared with them.
    func guestCreate(_ p: JSONValue, _ g: NetworkGuest, _ client: RemoteClient) async throws -> JSONValue {
        guard let fid = p["factory"]?.string, !fid.isEmpty else {
            throw RemoteError.badParams("factory: tasks from another MindWheel go to one of the factories shared with you.")
        }
        let f = try factory(fid, g, .see)
        var titles = p["titles"]?.strings ?? []
        if titles.isEmpty, let text = p["text"]?.string { titles = MindWheelEngine.quickTitles(text) }
        if titles.isEmpty, let t = p["title"]?.string { titles = [t] }
        titles = TaskRequests.cleanTitles(titles)
        guard !titles.isEmpty else { throw RemoteError.badParams("title, titles or text") }
        guard titles.count <= TaskRequests.maxTitles else { throw RemoteError.badParams("At most \(TaskRequests.maxTitles) tasks at once.") }
        let kind = p["kind"]?.string == "bug" ? "bug" : "pbi"
        let description = p["description"]?.string.map { String($0.prefix(TaskRequests.maxDescriptionLength)) }
        let can = permissions(g, f)
        let start = p["start"]?.bool == true && can.contains(.control)
        switch TeamAccess.adding(g, permissions: can, sharing: f.sharing) {
        case .never:
            throw RemoteError(code: "forbidden", message: "\(ownerName) doesn't let you add tasks to \(f.name).")
        case .direct:
            let scope = try scope(for: f, p["scope"]?.string)
            let r = await engine.createQuickWork(scope: scope, titles: titles, kind: kind, description: description,
                                                 sprint: "current", factory: f.id, start: start,
                                                 report: engine.quickWorkReporter(p, client))
            if !r.created.isEmpty {
                engine.factories.note(f.id, "\(g.name) added " + ActionText.list(r.created.map { c in c.number.map { "#\($0)" } ?? "“\(c.title)”" })
                                      + " from \(client.guestDevice).")
            }
            guard case .object(var o) = r.json else { return r.json }
            o["status"] = "added"
            return .object(o)
        case .approval:
            let scope = try scope(for: f, p["scope"]?.string)
            let r = try ask(TaskRequest(factory: f.id, factoryName: f.name, by: requester(g, client), titles: titles, kind: kind,
                                        description: description, scope: scope, start: start))
            return ["status": "pending", "created": [], "failed": [], "started": false,
                    "text": .string("Sent to \(ownerName) for approval: \(r.what) for \(f.name)."), "request": requestJSON(r, for: g)]
        }
    }

    /// `factory.queue` from a guest: work items already in the tracker, straight in or as a request.
    func queueAsGuest(_ params: JSONValue, _ f: Factory, _ g: NetworkGuest, _ client: RemoteClient) throws -> JSONValue {
        let items: [Int] = switch params["work_items"] {
        case .array(let a)?: a.compactMap { $0.int ?? $0.string.flatMap { Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "# "))) } }
        case .string(let s)?: s.split { ", ".contains($0) }.compactMap { Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "#"))) }
        case .number(let n)?: [Int(n)]
        default: []
        }
        guard !items.isEmpty else { return ActionOutcome.failed("Which work items?").json }
        switch adding(g, f) {
        case .never:
            throw RemoteError(code: "forbidden", message: "\(ownerName) doesn't let you add tasks to \(f.name).")
        case .direct:
            engine.factories.queue(f.id, items)
            engine.factories.note(f.id, "\(g.name) queued " + ActionText.list(items.map { "#\($0)" }) + " from \(client.guestDevice).")
            return ActionOutcome.done(ActionResult("Queued \(ActionText.list(items.map { "#\($0)" })) in \(f.name).")).json
        case .approval:
            let r = try ask(TaskRequest(factory: f.id, factoryName: f.name, by: requester(g, client), items: items,
                                        scope: f.rules.scopes.first ?? ""))
            return ["status": "done", "speech": .string("Sent to \(ownerName) for approval: \(r.what) for \(f.name)."),
                    "data": ["pending": true, "request": requestJSON(r, for: g)]]
        }
    }

    /// Keeps a new request and tells whoever may decide it.
    private func ask(_ request: TaskRequest) throws -> TaskRequest {
        do { try taskRequests.add(request) } catch let r as TaskRequests.Refusal { throw Self.remoteError(r) }
        saveTaskRequests()
        let r = taskRequests.request(request.id) ?? request
        engine.factories.note(r.factory, "\(r.by.name) asked to add \(r.what); it waits for approval.")
        engine.remote.sendPush(PushNote(title: r.headline, body: "Approve or decline it in MindWheel.", route: "factories", id: r.factory))
        changed(r)
        return r
    }

    // MARK: Deciding

    /// Approves or declines a request. `by` nil is the owner (on this Mac or a paired phone); a guest must be allowed
    /// to (`TeamAccess.mayDecide`). Approving makes or queues the tasks, in the request's scope and factory.
    @discardableResult
    public func decide(request id: String, approve: Bool, note: String? = nil, by g: NetworkGuest? = nil) async throws -> TaskRequest {
        engine.factories.loadIfNeeded()
        guard let r = taskRequests.request(id) else { throw RemoteError.notFound("That request is gone.") }
        if let g {
            guard let f = engine.factories.factory(r.factory), TeamAccess.maySee(g, r, permissions: permissions(g, f)) else {
                throw RemoteError.notFound("That request is gone.")
            }
            guard TeamAccess.mayDecide(g, r, permissions: permissions(g, f)) else {
                throw RemoteError(code: "forbidden", message: g.keyID == r.by.keyID
                    ? "Someone else has to approve your own request." : "\(ownerName) doesn't let you approve tasks.")
            }
        }
        let who = g.map { $0.isOwner ? ownerName : $0.name } ?? ownerName
        var decided: TaskRequest
        do {
            decided = try taskRequests.decide(id, approve: approve, by: who, byKey: g.flatMap { $0.isOwner ? nil : $0.keyID }, note: note)
        } catch let refusal as TaskRequests.Refusal { throw Self.remoteError(refusal) }
        saveTaskRequests()
        changed(decided)
        guard approve else {
            engine.factories.note(r.factory, "\(who) declined \(r.by.name)'s request to add \(r.what).")
            return decided
        }
        guard let f = engine.factories.factory(r.factory) else {
            taskRequests.finish(id, created: [], problem: "The factory is gone.")
            saveTaskRequests()
            decided = taskRequests.request(id) ?? decided
            changed(decided)
            return decided
        }
        var made: [Int] = []
        var problem: String?
        if !r.items.isEmpty {
            engine.factories.queue(f.id, r.items)
            made = r.items
        }
        if !r.titles.isEmpty {
            let q = await engine.createQuickWork(scope: r.scope.isEmpty ? (f.rules.scopes.first ?? "") : r.scope, titles: r.titles,
                                                 kind: r.kind, description: r.description, sprint: "current", factory: f.id, start: r.start)
            made += q.created.compactMap(\.number)
            if !q.failed.isEmpty { problem = q.failed.map { "“\($0.title)”: \($0.error)" }.joined(separator: "; ") }
        }
        taskRequests.finish(id, created: made, problem: problem)
        saveTaskRequests()
        decided = taskRequests.request(id) ?? decided
        engine.factories.note(f.id, "\(who) approved \(r.by.name)'s " + (made.isEmpty ? r.what : ActionText.list(made.map { "#\($0)" })) + ".")
        changed(decided)
        return decided
    }

    @discardableResult
    func withdraw(request id: String, by g: NetworkGuest) throws -> TaskRequest {
        let r: TaskRequest
        do { r = try taskRequests.withdraw(id, by: g.keyID) } catch let refusal as TaskRequests.Refusal { throw Self.remoteError(refusal) }
        saveTaskRequests()
        engine.factories.note(r.factory, "\(g.name) took back their request to add \(r.what).")
        changed(r)
        return r
    }

    /// Someone can't connect any more: what they asked for is declined.
    func dropRequests(from keyID: String, note: String) {
        let dropped = taskRequests.dropPending(from: keyID, by: ownerName, note: note)
        guard !dropped.isEmpty else { return }
        saveTaskRequests()
        dropped.forEach(changed)
    }

    /// Tells the owner's phones and shells, and the guests who may see it, that a request changed.
    private func changed(_ r: TaskRequest) {
        let data: JSONValue = ["id": .string(r.id), "factory": .string(r.factory), "status": .string(r.status.rawValue),
                               "pending": .number(Double(taskRequests.pending.count))]
        engine.remote.broadcast("factory.requests.changed", data)
        let f = engine.factories.factory(r.factory)
        engine.remote.broadcastGuests("factory.requests.changed", data) { g in
            !g.isOwner && TeamAccess.maySee(g, r, permissions: f.map { permissions(g, $0) } ?? [])
        }
    }

    // MARK: JSON

    func requestJSON(_ r: TaskRequest, for g: NetworkGuest?) -> JSONValue {
        let f = engine.factories.factory(r.factory)
        let canDecide: Bool = r.isPending && (g.map { g in f.map { TeamAccess.mayDecide(g, r, permissions: permissions(g, $0)) } ?? false } ?? true)
        var o: [String: JSONValue] = [
            "id": .string(r.id), "factory": .string(r.factory), "factoryName": .string(f?.name ?? r.factoryName),
            "by": ["id": .string(r.by.keyID), "name": .string(r.by.name), "email": .string(r.by.email), "device": .string(r.by.device),
                   "role": .string(r.by.role.rawValue), "words": .string(PersonKey.words(keyID: r.by.keyID))],
            "titles": .array(r.titles.map(JSONValue.string)), "items": .array(r.items.map { .number(Double($0)) }),
            "kind": .string(r.kind), "scope": .string(r.scope), "start": .bool(r.start),
            "at": .number(r.at.timeIntervalSince1970), "status": .string(r.status.rawValue),
            "headline": .string(r.headline), "created": .array(r.created.map { .number(Double($0)) }),
            "mine": .bool(g.map { $0.keyID == r.by.keyID } ?? false), "canDecide": .bool(canDecide),
        ]
        if let d = r.description { o["description"] = .string(d) }
        if let d = r.decidedBy { o["decidedBy"] = .string(d) }
        if let d = r.decidedAt { o["decidedAt"] = .number(d.timeIntervalSince1970) }
        if let n = r.note { o["note"] = .string(n) }
        if let p = r.problem { o["problem"] = .string(p) }
        return .object(o)
    }

    /// `factory.requests`: for the owner every request, for a guest their own and those they may decide.
    func requestsJSON(for g: NetworkGuest?, _ p: JSONValue) -> JSONValue {
        engine.factories.loadIfNeeded()
        let factory = p["factory"]?.string
        let onlyPending = p["status"]?.string == "pending"
        let list = taskRequests.listed({ r in
            if let factory, r.factory != factory { return false }
            if onlyPending, !r.isPending { return false }
            guard let g else { return true }
            let can = self.engine.factories.factory(r.factory).map { self.permissions(g, $0) } ?? []
            return TeamAccess.maySee(g, r, permissions: can)
        }, limit: p["limit"]?.int ?? 50)
        return ["requests": .array(list.map { requestJSON($0, for: g) }),
                "pending": .number(Double(list.filter(\.isPending).count))]
    }

    func decideJSON(_ p: JSONValue, by g: NetworkGuest?) async throws -> JSONValue {
        guard let id = p["id"]?.string, let d = p["decision"]?.string, ["approve", "decline"].contains(d) else {
            throw RemoteError.badParams("id and decision (approve, decline)")
        }
        let r = try await decide(request: id, approve: d == "approve", note: p["note"]?.string, by: g)
        return ["request": requestJSON(r, for: g)]
    }

    func withdrawJSON(_ p: JSONValue, by g: NetworkGuest) throws -> JSONValue {
        guard let id = p["id"]?.string else { throw RemoteError.badParams("id") }
        return ["request": requestJSON(try withdraw(request: id, by: g), for: g)]
    }
}

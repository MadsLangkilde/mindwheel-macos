import Foundation
import KBCore
import Testing
@testable import KBEngine

#if canImport(CryptoKit)
/// Roles and task requests, as the engine enforces them for other people's MindWheels.
@MainActor
@Suite struct TeamApprovalEngineTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("kb-team-\(UUID().uuidString)")

    func makeEngine(_ name: String = "host", dialer: CompanionDialing? = nil) throws -> (MindWheelEngine, FakeTransport) {
        let defaults = UserDefaults(suiteName: "kb-team-\(UUID().uuidString)")!
        let root = self.root.appendingPathComponent(name)
        let url = root.appendingPathComponent("kb.json")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try #"{"version": 1, "projects": [{"id": "alpha", "title": "Alpha", "paths": []}, {"id": "beta", "title": "Beta", "paths": []}]}"#
            .write(to: url, atomically: true, encoding: .utf8)
        let transport = FakeTransport()
        var platform = EnginePlatform(name: "Mac", machineWord: "Mac", secrets: MemorySecretStore(), transport: transport,
                                      defaults: defaults, pluginRoot: { "/nonexistent" })
        platform.dialer = dialer
        let engine = MindWheelEngine(rootPath: root.path, platform: platform, remoteFolder: root.appendingPathComponent("remote"))
        engine.isolate(in: root.appendingPathComponent("data"))
        engine.reload()
        var s = NetworkSettings()
        s.joining = .teamOnly
        engine.network.save(s)
        engine.remote.start()
        return (engine, transport)
    }

    /// Asks and waits for the answer to this request, whatever events come first.
    func ask(_ c: FakeConnection, _ method: String, _ params: JSONValue = [:]) async -> JSONValue {
        let id = UUID().uuidString
        c.onText?(JSONValue.object(["id": .string(id), "method": .string(method), "params": params]).jsonString)
        for _ in 0..<300 {
            if let answer = c.sent.last(where: { $0["id"]?.string == id }) { return answer }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return .null
    }

    /// Someone joins by an invite that makes them an operator of `factory`; their key id.
    func join(_ engine: MindWheelEngine, _ listener: FakeListener, _ name: String, factory: String,
              role: MemberRole = .member) async throws -> (FakeConnection, String) {
        let key = PersonKey.make(name: name, email: "\(name.lowercased())@x.dk")
        let invite = engine.network.createInvite(note: name, factories: [factory: .operator], days: 1, uses: 1)
        let c = FakeConnection()
        listener.onConnection?(c)
        let nonce = await ask(c, "join.challenge")["result"]?["nonce"]?.string ?? ""
        let joined = await ask(c, "join", [
            "person": ["name": .string(name), "email": .string(key.email), "key": .string(key.publicKey)],
            "device": .string("\(name)'s MacBook"), "platform": "mac", "invite": .string(invite.code),
            "signature": .string(key.sign(PersonKey.joinMessage(nonce: nonce, fingerprint: listener.fingerprint))),
        ])
        #expect(joined["result"]?["status"]?.string == "admitted")
        if role != .member { engine.network.setRole(key.keyID, role) }
        return (c, key.keyID)
    }

    func factory(_ engine: MindWheelEngine) -> String {
        var rules = FactoryRules()
        rules.scopes = ["alpha"]
        return engine.factories.save(id: nil, name: "API", rules: rules)
    }

    @Test func aMemberAsksAnAdminApprovesAndTheRequesterSeesIt() async throws {
        let (engine, transport) = try makeEngine()
        let listener = try #require(transport.listener)
        let id = factory(engine)
        let (anna, annaKey) = try await join(engine, listener, "Anna", factory: id)
        let (bo, _) = try await join(engine, listener, "Bo", factory: id, role: .admin)

        let shared = await ask(anna, "factories.shared")["result"]?["factories"]?.array?.first
        #expect(shared?["adding"]?.string == "approval")
        #expect(await ask(anna, "hello")["result"]?["you"]?["role"]?.string == "member")

        // Anna's queueing waits for approval; what she claims about herself doesn't count.
        let queued = await ask(anna, "action.run", ["name": "factory.queue", "params": [
            "factory": .string(id), "work_items": [12, 14], "by": ["id": "someone-else", "name": "Mads"],
        ]])
        #expect(queued["result"]?["status"]?.string == "done", "\(queued)")
        #expect(queued["result"]?["data"]?["pending"]?.bool == true)
        #expect(engine.factories.factory(id)?.queued.isEmpty == true)
        let request = try #require(engine.network.pendingTaskRequests.first)
        #expect(request.by.keyID == annaKey && request.by.name == "Anna" && request.by.device == "Anna's MacBook")
        #expect(request.items == [12, 14])

        // She can't approve it herself, nor anything that isn't there.
        let own = await ask(anna, "factory.request.decide", ["id": .string(request.id), "decision": "approve"])
        #expect(own["error"]?["code"]?.string == "forbidden")
        #expect(await ask(anna, "factory.request.decide", ["id": "made-up", "decision": "approve"])["error"]?["code"]?.string == "not_found")
        let mine = await ask(anna, "factory.requests")["result"]?["requests"]?.array ?? []
        #expect(mine.count == 1 && mine.first?["mine"]?.bool == true && mine.first?["canDecide"]?.bool == false)

        // Bo, an admin who sees the factory, may.
        let theirs = await ask(bo, "factory.requests", ["status": "pending"])["result"]?["requests"]?.array ?? []
        #expect(theirs.first?["canDecide"]?.bool == true && theirs.first?["by"]?["name"]?.string == "Anna")
        let approved = await ask(bo, "factory.request.decide", ["id": .string(request.id), "decision": "approve", "note": "Go ahead"])
        #expect(approved["result"]?["request"]?["status"]?.string == "approved", "\(approved)")
        #expect(engine.factories.factory(id)?.queued == [12, 14])
        #expect(engine.network.taskRequests.request(request.id)?.decidedBy == "Bo")
        #expect(engine.network.taskRequests.request(request.id)?.note == "Go ahead")
        #expect(anna.sent.contains { $0["event"]?.string == "factory.requests.changed" && $0["data"]?["status"]?.string == "approved" })
        let twice = await ask(bo, "factory.request.decide", ["id": .string(request.id), "decision": "decline"])
        #expect(twice["error"]?["code"]?.string == "bad_params")

        // It stays on record, read back from disk.
        #expect(TaskRequests.load(engine.network.taskRequestsURL).request(request.id)?.status == .approved)
    }

    @Test func newTasksFromAMemberWaitAndTheOwnerDeclines() async throws {
        let (engine, transport) = try makeEngine()
        let listener = try #require(transport.listener)
        let id = factory(engine)
        let hidden = engine.factories.save(id: nil, name: "Secret", rules: FactoryRules())
        let (anna, annaKey) = try await join(engine, listener, "Anna", factory: id)

        let pending = await ask(anna, "work.create", ["factory": .string(id), "text": "- Add search\n- Fix paging", "start": true])
        #expect(pending["result"]?["status"]?.string == "pending", "\(pending)")
        #expect(pending["result"]?["created"]?.array?.isEmpty == true)
        #expect(pending["result"]?["text"]?.string?.contains("for approval") == true)
        let r = try #require(engine.network.pendingTaskRequests.first)
        #expect(r.titles == ["Add search", "Fix paging"] && r.scope == "alpha" && r.start)

        // Tampering: another scope, a factory she can't see, no factory, too many tasks.
        #expect(await ask(anna, "work.create", ["factory": .string(id), "title": "X", "scope": "beta"])["error"]?["code"]?.string == "bad_params")
        #expect(await ask(anna, "work.create", ["factory": .string(hidden), "title": "X"])["error"]?["code"]?.string == "not_found")
        #expect(await ask(anna, "work.create", ["title": "X"])["error"]?["code"]?.string == "bad_params")
        let many = JSONValue.array((0...TaskRequests.maxTitles).map { .string("T\($0)") })
        #expect(await ask(anna, "work.create", ["factory": .string(id), "titles": many])["error"]?["code"]?.string == "bad_params")
        #expect(engine.network.pendingTaskRequests.count == 1)

        // The owner's phone sees it and declines it with a note.
        let phone = RemoteClient(FakeConnection())
        let list = try await engine.call("factory.requests", [:], from: phone)
        #expect(list["requests"]?.array?.first?["canDecide"]?.bool == true)
        #expect(try await engine.call("network.get", [:], from: phone)["pendingRequests"]?.int == 1)
        let declined = try await engine.call("factory.request.decide", ["id": .string(r.id), "decision": "decline", "note": "Next sprint"], from: phone)
        #expect(declined["request"]?["status"]?.string == "declined")
        #expect(declined["request"]?["decidedBy"]?.string == engine.network.ownerName)
        let seen = await ask(anna, "factory.requests")["result"]?["requests"]?.array?.first
        #expect(seen?["status"]?.string == "declined" && seen?["note"]?.string == "Next sprint")

        // A withdrawn request is hers alone to withdraw.
        _ = await ask(anna, "work.create", ["factory": .string(id), "title": "Later"])
        let next = try #require(engine.network.pendingTaskRequests.first)
        let (bo, _) = try await join(engine, listener, "Bo", factory: id)
        #expect(await ask(bo, "factory.request.withdraw", ["id": .string(next.id)])["error"]?["code"]?.string == "not_found")
        #expect(await ask(bo, "factory.requests")["result"]?["requests"]?.array?.isEmpty == true)
        let back = await ask(anna, "factory.request.withdraw", ["id": .string(next.id)])
        #expect(back["result"]?["request"]?["status"]?.string == "withdrawn")

        // Blocking someone declines what they have waiting.
        _ = await ask(anna, "work.create", ["factory": .string(id), "title": "Once more"])
        #expect(engine.network.pendingTaskRequests.count == 1)
        engine.network.setStatus(annaKey, .blocked)
        #expect(engine.network.pendingTaskRequests.isEmpty)
    }

    @Test func viewersCantAddAndExceptionsAddDirectly() async throws {
        let (engine, transport) = try makeEngine()
        let listener = try #require(transport.listener)
        let id = factory(engine)
        let (anna, annaKey) = try await join(engine, listener, "Anna", factory: id, role: .viewer)

        let shared = await ask(anna, "factories.shared")["result"]?["factories"]?.array?.first
        #expect(shared?["adding"]?.string == "never")
        #expect(shared?["can"]?.strings == ["see", "view"])
        #expect(await ask(anna, "work.create", ["factory": .string(id), "title": "X"])["error"]?["code"]?.string == "forbidden")
        #expect(await ask(anna, "action.run", ["name": "factory.queue", "params": ["factory": .string(id), "work_items": [3]]])["error"]?["code"]?.string == "forbidden")

        // An exception for her, as a member, lets her queue at once.
        engine.network.setRole(annaKey, .member)
        engine.factories.editSharing(id) { $0.adding = FactoryAdding(people: [annaKey: .direct]) }
        #expect(await ask(anna, "factories.shared")["result"]?["factories"]?.array?.first?["adding"]?.string == "direct")
        let direct = await ask(anna, "action.run", ["name": "factory.queue", "params": ["factory": .string(id), "work_items": [3]]])
        #expect(direct["result"]?["status"]?.string == "done", "\(direct)")
        #expect(engine.factories.factory(id)?.queued == [3])
        #expect(engine.network.pendingTaskRequests.isEmpty)

        // An older phone saving sharing without `adding` keeps it.
        let phone = RemoteClient(FakeConnection())
        let got = try await engine.call("factory.sharing.get", ["id": .string(id)], from: phone)
        #expect(got["sharing"]?["adding"]?["people"]?[annaKey]?.string == "direct")
        #expect(got["addingChoices"]?.array?.count == 3)
        _ = try await engine.call("factory.sharing.save", ["id": .string(id), "sharing": ["visibility": "private", "rules": got["sharing"]?["rules"] ?? []]], from: phone)
        #expect(engine.factories.factory(id)?.sharing?.adding?.people[annaKey] == .direct)

        // The owner sets roles from the phone.
        _ = try await engine.call("network.person", ["id": .string(annaKey), "role": "admin"], from: phone)
        #expect(engine.network.people.person(annaKey)?.role == .admin)
        let people = try await engine.call("network.get", [:], from: phone)["people"]?.array ?? []
        #expect(people.first { $0["id"]?.string == annaKey }?["role"]?.string == "admin")
        await #expect(throws: RemoteError.self) { try await engine.call("network.person", ["id": .string(annaKey), "role": "owner"], from: phone) }
    }

    @Test func aGuestMacSendsTasksForApprovalAndSeesTheAnswer() async throws {
        let (host, transport) = try makeEngine("host")
        let listener = try #require(transport.listener)
        let id = factory(host)
        let invite = host.network.createInvite(note: "", factories: [id: .operator], days: 1, uses: 1)
        for _ in 0..<200 where host.remote.addresses.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        let dialer = PipeDialer { conn in listener.onConnection?(conn) }
        let (guest, _) = try makeEngine("guest", dialer: dialer)
        let opened = try guest.links.open(invite: host.network.inviteLink(invite))
        let remote = try #require(guest.links.mindwheels[opened.id])
        for _ in 0..<300 where remote.factories.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(remote.role == .member)
        #expect(remote.factories.first?.adding == .approval)

        let line = try await remote.addTasks(factory: id, scope: remote.factories.first?.scopes.first?.id, text: "Add search\nFix paging")
        #expect(line.contains("for approval"), "\(line)")
        for _ in 0..<300 where remote.taskRequests.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        let mine = try #require(remote.taskRequests.first)
        #expect(mine.mine && !mine.canDecide && mine.request.titles == ["Add search", "Fix paging"])

        try await host.network.decide(request: mine.id, approve: false, note: "Not now")
        for _ in 0..<300 where remote.taskRequests.first?.request.status == .pending { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(remote.taskRequests.first?.request.status == .declined)
        #expect(remote.taskRequests.first?.request.note == "Not now")

        // Made an admin, the guest is told and may now decide others' requests.
        let key = try #require(host.network.people.people.first?.id)
        host.network.setRole(key, .admin)
        for _ in 0..<300 where remote.role != .admin || remote.factories.first?.adding != .direct { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(remote.role == .admin)
        #expect(remote.factories.first?.adding == .direct)
    }
}
#endif

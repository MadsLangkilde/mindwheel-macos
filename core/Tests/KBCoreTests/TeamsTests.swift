import Foundation
import Testing
@testable import KBCore

/// Roles on a MindWheel, how each may add tasks to a factory, and task requests waiting for approval.
@Suite struct TeamsTests {
    var on: NetworkSettings {
        var s = NetworkSettings()
        s.joining = .ask
        return s
    }

    func guest(_ key: String, _ role: MemberRole = .member, status: NetworkPerson.Status = .approved) -> NetworkGuest {
        NetworkGuest(keyID: key, name: key.capitalized, email: "", status: status, role: role)
    }

    func request(by key: String = "anna", titles: [String] = ["Fix login"], items: [Int] = [], at: Date = Date()) -> TaskRequest {
        TaskRequest(factory: "f1", factoryName: "API", by: .init(keyID: key, name: key.capitalized), titles: titles, items: items,
                    scope: "alpha", at: at)
    }

    @Test func aRoleCapsOrLiftsWhatAFactoryShares() {
        let operatorRule = FactorySharing(rules: [AccessRule(who: .trusted, role: .operator)])
        let open = FactorySharing(visibility: .network, rules: [AccessRule(who: .person("anna"), role: .operator),
                                                                AccessRule(who: .person("bo"), role: .viewer),
                                                                AccessRule(who: .person("cy"), role: .editor)])
        #expect(NetworkAccess.permissions(guest("anna"), sharing: open, settings: on) == FactoryRole.operator.permissions)
        #expect(NetworkAccess.permissions(guest("anna", .viewer), sharing: open, settings: on) == [.see, .view])
        #expect(NetworkAccess.permissions(guest("cy", .viewer), sharing: open, settings: on) == [.see, .view])
        #expect(NetworkAccess.permissions(guest("bo", .admin), sharing: open, settings: on) == [.see, .view, .answer, .control])
        // An admin isn't shown a private factory that doesn't name them.
        #expect(NetworkAccess.permissions(guest("dan", .admin), sharing: operatorRule, settings: on).isEmpty)
        #expect(NetworkAccess.permissions(guest("dan", .admin), sharing: nil, settings: on).isEmpty)
        let owner = NetworkGuest(keyID: "me", name: "Me", email: "", status: .owner, role: .viewer)
        #expect(NetworkAccess.permissions(owner, sharing: nil, settings: on) == Set(FactoryPermission.allCases))
    }

    @Test func eachRoleAddsTasksAsTheFactorySays() {
        let seen: Set<FactoryPermission> = [.see, .view]
        #expect(TeamAccess.adding(guest("a", .admin), permissions: seen, sharing: nil) == .direct)
        #expect(TeamAccess.adding(guest("m"), permissions: seen, sharing: nil) == .approval)
        #expect(TeamAccess.adding(guest("v", .viewer), permissions: seen, sharing: nil) == .never)
        // Nothing for a factory they can't see, nor from someone blocked; the owner always adds.
        #expect(TeamAccess.adding(guest("a", .admin), permissions: [], sharing: nil) == .never)
        #expect(TeamAccess.adding(guest("a", .admin, status: .blocked), permissions: seen, sharing: nil) == .never)
        #expect(TeamAccess.adding(NetworkGuest(keyID: "me", name: "", email: "", status: .owner), permissions: [], sharing: nil) == .direct)
        // Someone who came in without asking adds nothing unless the factory names them.
        let open = NetworkGuest(keyID: "x", name: "X", email: "", via: .open, role: .admin)
        #expect(TeamAccess.adding(open, permissions: seen, sharing: nil) == .never)
        #expect(TeamAccess.adding(open, permissions: seen, sharing: FactorySharing(adding: FactoryAdding(people: ["x": .approval]))) == .approval)

        var s = FactorySharing()
        s.adding = FactoryAdding(roles: [.admin: .approval, .member: .never, .viewer: .never], people: ["v": .approval, "m2": .direct])
        #expect(TeamAccess.adding(guest("a", .admin), permissions: seen, sharing: s) == .approval)
        #expect(TeamAccess.adding(guest("m"), permissions: seen, sharing: s) == .never)
        #expect(TeamAccess.adding(guest("m2"), permissions: seen, sharing: s) == .direct)
        #expect(TeamAccess.adding(guest("v", .viewer), permissions: seen, sharing: s) == .approval)
    }

    @Test func onlyOwnersAndAdminsWhoSeeTheFactoryDecideAndNeverTheirOwn() {
        let r = request(by: "anna")
        let seen: Set<FactoryPermission> = [.see]
        #expect(TeamAccess.mayDecide(NetworkGuest(keyID: "me", name: "", email: "", status: .owner), r, permissions: []))
        #expect(TeamAccess.mayDecide(guest("bo", .admin), r, permissions: seen))
        #expect(!TeamAccess.mayDecide(guest("bo", .admin), r, permissions: []))
        #expect(!TeamAccess.mayDecide(guest("bo"), r, permissions: Set(FactoryPermission.allCases)))
        #expect(!TeamAccess.mayDecide(guest("anna", .admin), r, permissions: seen))
        #expect(!TeamAccess.mayDecide(guest("bo", .admin, status: .blocked), r, permissions: seen))
        #expect(TeamAccess.maySee(guest("anna", .viewer), r, permissions: []))
        #expect(!TeamAccess.maySee(guest("cy"), r, permissions: seen))
    }

    @Test func oldFilesReadAsMembersWithTheDefaultRule() throws {
        let person = #"{"id":"k","key":"AAAA","name":"Anna","email":"a@x.dk","status":"approved","via":"invite","devices":[],"added":"2026-12-01T10:00:00Z"}"#
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        let p = try d.decode(NetworkPerson.self, from: Data(person.utf8))
        #expect(p.role == .member && p.via == .invite)
        let sharing = try JSONDecoder().decode(FactorySharing.self, from: Data(#"{"visibility":"network","rules":[]}"#.utf8))
        #expect(sharing.adding == nil)

        let a = FactoryAdding(roles: [.member: .direct], people: ["k": .never])
        let back = try JSONDecoder().decode(FactoryAdding.self, from: JSONEncoder().encode(a))
        #expect(back.mode(for: .member) == .direct && back.mode(for: .admin) == .direct && back.mode(for: .viewer) == .never)
        #expect(back.people == ["k": .never])
        let odd = try JSONDecoder().decode(FactoryAdding.self, from: Data(#"{"roles":{"member":"sometimes","owner":"direct"},"people":{"x":"?"}}"#.utf8))
        #expect(odd == FactoryAdding())
    }

    @Test func requestsAreCleanedAndLimited() throws {
        var store = TaskRequests()
        try store.add(request(titles: ["  Fix login  ", "", String(repeating: "x", count: 500)]))
        #expect(store.requests[0].titles == ["Fix login", String(repeating: "x", count: TaskRequests.maxTitleLength)])
        #expect(throws: TaskRequests.Refusal.self) { try store.add(request(titles: [" "])) }
        #expect(throws: TaskRequests.Refusal.self) { try store.add(request(titles: (0...TaskRequests.maxTitles).map { "T\($0)" })) }
        try store.add(request(titles: [], items: [12, 12, -1, 14]))
        #expect(store.requests[1].items == [12, 14])
        for i in 2..<TaskRequests.maxPendingPerPerson { try store.add(request(titles: ["T\(i)"])) }
        #expect(throws: TaskRequests.Refusal.self) { try store.add(request(titles: ["One too many"])) }
        try store.add(request(by: "bo"))
        #expect(store.pending.count == TaskRequests.maxPendingPerPerson + 1)
    }

    @Test func decidingWithdrawingAndDropping() throws {
        var store = TaskRequests()
        let r = request(by: "anna")
        try store.add(r)
        #expect(throws: TaskRequests.Refusal(.forbidden, "Someone else has to approve your own request.")) {
            try store.decide(r.id, approve: true, by: "Anna", byKey: "anna", note: nil)
        }
        #expect(throws: TaskRequests.Refusal.self) { try store.withdraw(r.id, by: "bo") }
        let done = try store.decide(r.id, approve: false, by: "Mads", byKey: nil, note: "  Not this sprint  ")
        #expect(done.status == .declined && done.decidedBy == "Mads" && done.note == "Not this sprint")
        #expect(throws: TaskRequests.Refusal.self) { try store.decide(r.id, approve: true, by: "Mads", byKey: nil, note: nil) }
        #expect(throws: TaskRequests.Refusal.self) { try store.decide("nope", approve: true, by: "Mads", byKey: nil, note: nil) }

        let second = request(by: "anna", titles: ["Two"])
        try store.add(second)
        #expect(try store.withdraw(second.id, by: "anna").status == .withdrawn)

        let third = request(by: "anna", titles: ["Three"])
        try store.add(third)
        try store.decide(third.id, approve: true, by: "Bo", byKey: "bo", note: "")
        store.finish(third.id, created: [], problem: "The tracker said no.")
        #expect(store.request(third.id)?.status == .failed && store.request(third.id)?.note == nil)

        let fourth = request(by: "anna", titles: ["Four"])
        try store.add(fourth)
        let dropped = store.dropPending(from: "anna", by: "Mads", note: "Blocked")
        #expect(dropped.map(\.id) == [fourth.id] && store.pending.isEmpty)
    }

    @Test func listingPutsPendingFirstAndKeepsTheLatestDecided() throws {
        var store = TaskRequests()
        let old = Date(timeIntervalSince1970: 1_000)
        for i in 0..<(TaskRequests.keepDecided + 5) {
            let r = request(by: "p\(i)", at: old.addingTimeInterval(Double(i)))
            try store.add(r)
            try store.decide(r.id, approve: true, by: "Mads", byKey: nil, note: nil, now: old.addingTimeInterval(Double(i)))
        }
        let waiting = request(by: "anna", at: old)
        try store.add(waiting)
        #expect(store.requests.count == TaskRequests.keepDecided + 1)
        let listed = store.listed(limit: 3)
        #expect(listed.first?.id == waiting.id && listed.count == 3)
        #expect(listed[1].by.keyID == "p\(TaskRequests.keepDecided + 4)")
        #expect(request(titles: ["A", "B"]).headline == "Anna wants to add 2 tasks to API")
        #expect(request(titles: [], items: [3, 4]).what == "#3 and #4")
    }

    @Test func whatAnotherMindWheelSendsDecodes() throws {
        let v = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
        {"id":"r1","factory":"f1","factoryName":"API","by":{"id":"k","name":"Anna","role":"viewer","device":"Pixel"},
         "titles":["A"],"items":[],"kind":"bug","scope":"alpha","start":false,"at":1000,"status":"declined",
         "decidedBy":"Mads","decidedAt":2000,"note":"Later","created":[],"mine":true,"canDecide":false}
        """#.utf8))
        let r = try #require(SharedTaskRequest.decode(v))
        #expect(r.mine && !r.canDecide)
        #expect(r.request.by.role == .viewer && r.request.kind == "bug" && r.request.status == .declined)
        #expect(r.request.decidedAt == Date(timeIntervalSince1970: 2000) && r.request.note == "Later")
        #expect(SharedTaskRequest.decode(["id": "x"]) == nil)

        let f = SharedFactory.decode(["id": "f1", "name": "API", "adding": "approval", "requestsPending": 2])
        #expect(f?.adding == .approval && f?.requestsPending == 2)
        #expect(SharedFactory.decode(["id": "f1", "name": "API"])?.adding == .never)
    }
}

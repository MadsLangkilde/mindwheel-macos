import Foundation

// Teams on a MindWheel (docs/teams.md): each person the owner let in has a role on this MindWheel, each factory says
// how each role may add tasks to it, and a task from someone who needs approval waits as a request until the owner
// or an admin approves or declines it. Every MindWheel decides this for itself, for its own factories.

/// What someone is on this MindWheel, set by its owner. The same person can be an admin on one MindWheel and a viewer
/// on another: each keeps its own.
public enum MemberRole: String, Codable, CaseIterable, Sendable, Identifiable {
    case admin, member, viewer

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .admin: "Admin"
        case .member: "Member"
        case .viewer: "Viewer"
        }
    }

    public var summary: String {
        switch self {
        case .admin: "Approves others' tasks. Also answers, starts and stops the factories shared with them."
        case .member: "Does what each factory's sharing allows, and adds tasks as each factory says."
        case .viewer: "Only looks: never answers, controls, changes or adds, whatever a factory's sharing says."
        }
    }
}

/// How someone may add tasks to a factory.
public enum TaskAdding: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Their tasks go into the factory at once.
    case direct
    /// Their tasks wait for the owner or an admin to approve them.
    case approval
    /// They can't add tasks to it.
    case never

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .direct: "Add directly"
        case .approval: "Needs approval"
        case .never: "Can't add"
        }
    }
}

/// One factory's rule for adding tasks: a way per role, and exceptions for single people (by key id).
public struct FactoryAdding: Codable, Equatable, Sendable {
    public var roles: [MemberRole: TaskAdding]
    public var people: [String: TaskAdding]

    public static let defaults: [MemberRole: TaskAdding] = [.admin: .direct, .member: .approval, .viewer: .never]

    public init(roles: [MemberRole: TaskAdding] = FactoryAdding.defaults, people: [String: TaskAdding] = [:]) {
        self.roles = roles
        self.people = people
    }

    public func mode(for role: MemberRole) -> TaskAdding { roles[role] ?? Self.defaults[role] ?? .never }

    enum CodingKeys: String, CodingKey { case roles, people }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let r = (try? c.decodeIfPresent([String: String].self, forKey: .roles)) ?? [:]
        var roles = Self.defaults
        for (k, v) in r { if let role = MemberRole(rawValue: k), let m = TaskAdding(rawValue: v) { roles[role] = m } }
        self.roles = roles
        let p = (try? c.decodeIfPresent([String: String].self, forKey: .people)) ?? [:]
        people = p.compactMapValues(TaskAdding.init(rawValue:))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Dictionary(uniqueKeysWithValues: MemberRole.allCases.map { ($0.rawValue, mode(for: $0).rawValue) }), forKey: .roles)
        try c.encode(people.mapValues(\.rawValue), forKey: .people)
    }
}

/// A request to add tasks to a factory from someone who needs approval, kept on the MindWheel that runs the factory
/// with who asked, who decided and when: the factory's audit trail of what others added.
public struct TaskRequest: Codable, Equatable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable {
        case pending, approved, declined
        /// The requester took it back before anyone decided.
        case withdrawn
        /// It was approved, but the tasks couldn't be made.
        case failed
    }

    public struct Person: Codable, Equatable, Sendable {
        public var keyID: String
        public var name: String
        public var email: String
        public var device: String
        public var role: MemberRole

        public init(keyID: String, name: String, email: String = "", device: String = "", role: MemberRole = .member) {
            self.keyID = keyID
            self.name = name
            self.email = email
            self.device = device
            self.role = role
        }
    }

    public var id: String
    public var factory: String
    public var factoryName: String
    public var by: Person
    /// New tasks, one work item each.
    public var titles: [String]
    /// Work items already in the tracker, to queue.
    public var items: [Int]
    public var kind: String
    public var description: String?
    /// The scope new tasks are made in: one of the factory's.
    public var scope: String
    /// Start the factory once they are in, when it isn't taking work.
    public var start: Bool
    public var at: Date
    public var status: Status
    public var decidedBy: String?
    public var decidedAt: Date?
    /// The approver's note to the requester.
    public var note: String?
    /// The work items made or queued once approved.
    public var created: [Int]
    public var problem: String?

    public init(id: String = UUID().uuidString.lowercased(), factory: String, factoryName: String, by: Person,
                titles: [String] = [], items: [Int] = [], kind: String = "pbi", description: String? = nil,
                scope: String = "", start: Bool = false, at: Date = Date()) {
        self.id = id
        self.factory = factory
        self.factoryName = factoryName
        self.by = by
        self.titles = titles
        self.items = items
        self.kind = kind == "bug" ? "bug" : "pbi"
        self.description = description
        self.scope = scope
        self.start = start
        self.at = at
        status = .pending
        created = []
    }

    public var isPending: Bool { status == .pending }

    /// How many tasks it adds.
    public var count: Int { titles.count + items.count }

    /// "2 tasks" or "#12 and #14".
    public var what: String {
        if titles.isEmpty { return items.map { "#\($0)" }.joined(separator: items.count == 2 ? " and " : ", ") }
        return titles.count == 1 ? "“\(titles[0])”" : "\(titles.count) tasks"
    }

    /// The line an approver sees.
    public var headline: String {
        "\(by.name.isEmpty ? "Someone" : by.name) wants to add \(what) to \(factoryName)"
    }
}

/// The requests one MindWheel keeps: all pending ones and the latest decided ones.
public struct TaskRequests: Codable, Equatable, Sendable {
    public var requests: [TaskRequest] = []

    public static let maxTitles = 20
    public static let maxTitleLength = 200
    public static let maxDescriptionLength = 4000
    public static let maxPendingPerPerson = 10
    public static let maxPending = 100
    public static let keepDecided = 200

    public init(requests: [TaskRequest] = []) { self.requests = requests }

    public struct Refusal: Error, Equatable, LocalizedError {
        public enum Code: String, Sendable { case badParams = "bad_params", forbidden, notFound = "not_found" }
        public var code: Code
        public var message: String
        public init(_ code: Code, _ message: String) {
            self.code = code
            self.message = message
        }
        public var errorDescription: String? { message }
    }

    public func request(_ id: String) -> TaskRequest? { requests.first { $0.id == id } }

    public var pending: [TaskRequest] { requests.filter(\.isPending).sorted { $0.at < $1.at } }

    /// Titles as a person typed them: trimmed, empty ones dropped, too long ones cut.
    public static func cleanTitles(_ titles: [String]) -> [String] {
        titles.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxTitleLength)) }.filter { !$0.isEmpty }
    }

    /// Keeps a new request, unless it is empty, too big, or its requester or this MindWheel has too many waiting.
    public mutating func add(_ r: TaskRequest) throws {
        var r = r
        r.titles = Self.cleanTitles(r.titles)
        var seen = Set<Int>()
        r.items = r.items.filter { $0 > 0 && seen.insert($0).inserted }
        r.description = r.description.map { String($0.prefix(Self.maxDescriptionLength)) }
        guard r.count > 0 else { throw Refusal(.badParams, "Which tasks?") }
        guard r.count <= Self.maxTitles else { throw Refusal(.badParams, "At most \(Self.maxTitles) tasks at once.") }
        let waiting = pending
        guard waiting.filter({ $0.by.keyID == r.by.keyID }).count < Self.maxPendingPerPerson else {
            throw Refusal(.forbidden, "You have \(Self.maxPendingPerPerson) requests waiting for approval already. Wait for those first.")
        }
        guard waiting.count < Self.maxPending else { throw Refusal(.forbidden, "Too many requests are waiting for approval here. Try again later.") }
        requests.append(r)
        prune()
    }

    /// Approves or declines a pending request. `byKey` is the approver's key id (nil: the owner), who may never decide
    /// their own.
    @discardableResult
    public mutating func decide(_ id: String, approve: Bool, by name: String, byKey: String?, note: String?,
                                now: Date = Date()) throws -> TaskRequest {
        guard let i = requests.firstIndex(where: { $0.id == id }) else { throw Refusal(.notFound, "That request is gone.") }
        guard requests[i].isPending else { throw Refusal(.badParams, "That request was already \(requests[i].status.rawValue).") }
        if let byKey, byKey == requests[i].by.keyID { throw Refusal(.forbidden, "Someone else has to approve your own request.") }
        requests[i].status = approve ? .approved : .declined
        requests[i].decidedBy = name
        requests[i].decidedAt = now
        let n = String((note ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(1000))
        requests[i].note = n.isEmpty ? nil : n
        return requests[i]
    }

    /// The requester takes back a request nobody decided yet.
    @discardableResult
    public mutating func withdraw(_ id: String, by keyID: String, now: Date = Date()) throws -> TaskRequest {
        guard let i = requests.firstIndex(where: { $0.id == id && $0.by.keyID == keyID }) else {
            throw Refusal(.notFound, "That request is gone.")
        }
        guard requests[i].isPending else { throw Refusal(.badParams, "That request was already \(requests[i].status.rawValue).") }
        requests[i].status = .withdrawn
        requests[i].decidedAt = now
        return requests[i]
    }

    /// What came of an approved request: the work items made or queued, or why it couldn't be done.
    public mutating func finish(_ id: String, created: [Int], problem: String?) {
        guard let i = requests.firstIndex(where: { $0.id == id }) else { return }
        requests[i].created = created
        requests[i].problem = problem
        if created.isEmpty, problem != nil { requests[i].status = .failed }
    }

    /// Declines every pending request from someone (they were blocked or forgotten).
    public mutating func dropPending(from keyID: String, by name: String, note: String, now: Date = Date()) -> [TaskRequest] {
        var out: [TaskRequest] = []
        for i in requests.indices where requests[i].isPending && requests[i].by.keyID == keyID {
            requests[i].status = .declined
            requests[i].decidedBy = name
            requests[i].decidedAt = now
            requests[i].note = note
            out.append(requests[i])
        }
        return out
    }

    /// Newest first, pending ones before the rest.
    public func listed(_ include: (TaskRequest) -> Bool = { _ in true }, limit: Int = 50) -> [TaskRequest] {
        let chosen = requests.filter(include)
        let open = chosen.filter(\.isPending).sorted { $0.at > $1.at }
        let done = chosen.filter { !$0.isPending }.sorted { ($0.decidedAt ?? $0.at) > ($1.decidedAt ?? $1.at) }
        return Array((open + done).prefix(max(limit, open.count)))
    }

    private mutating func prune() {
        let done = requests.filter { !$0.isPending }.sorted { ($0.decidedAt ?? $0.at) > ($1.decidedAt ?? $1.at) }
        guard done.count > Self.keepDecided else { return }
        let drop = Set(done.dropFirst(Self.keepDecided).map(\.id))
        requests.removeAll { drop.contains($0.id) }
    }

    public mutating func keepRecent() { prune() }

    public static func load(_ url: URL) -> TaskRequests {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: url)).flatMap { try? d.decode(TaskRequests.self, from: $0) } ?? TaskRequests()
    }

    public func save(_ url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        if let data = try? e.encode(self) { try? data.write(to: url, options: .atomic) }
    }
}

/// The decisions about members: what a role does to a factory's permissions, how someone may add tasks, and who may
/// approve a request.
public enum TeamAccess {
    /// A viewer keeps only seeing and viewing; an admin also answers and controls what is shared with them.
    public static func capped(_ p: Set<FactoryPermission>, role: MemberRole) -> Set<FactoryPermission> {
        switch role {
        case .viewer: return p.intersection([.see, .view])
        case .member: return p
        case .admin: return p.contains(.see) ? FactoryPermission.normalized(p.union([.view, .answer, .control])) : p
        }
    }

    /// How `guest` may add tasks to a factory they have `permissions` on. The owner's own MindWheels add directly; a
    /// factory they can't see takes nothing from them; then their own exception, then their role's way. Someone who
    /// came in without asking (`via: open`, on no team list) adds nothing unless the factory names them.
    public static func adding(_ guest: NetworkGuest, permissions: Set<FactoryPermission>, sharing: FactorySharing?) -> TaskAdding {
        if guest.isOwner { return .direct }
        guard guest.status != .blocked, permissions.contains(.see) else { return .never }
        let a = sharing?.adding ?? FactoryAdding()
        if let own = a.people[guest.keyID] { return own }
        return guest.isTrusted ? a.mode(for: guest.role) : .never
    }

    /// Whether `guest` may approve or decline `request`: the owner's own MindWheels, or an admin who can see the
    /// factory, never for their own request.
    public static func mayDecide(_ guest: NetworkGuest, _ request: TaskRequest, permissions: Set<FactoryPermission>) -> Bool {
        if guest.isOwner { return true }
        guard guest.status != .blocked, guest.role == .admin, permissions.contains(.see) else { return false }
        return guest.keyID != request.by.keyID
    }

    /// Whether `guest` may see `request` at all: their own, or one they may decide.
    public static func maySee(_ guest: NetworkGuest, _ request: TaskRequest, permissions: Set<FactoryPermission>) -> Bool {
        guest.keyID == request.by.keyID || guest.isOwner || (guest.role == .admin && permissions.contains(.see) && guest.status != .blocked)
    }
}

extension TaskRequest.Status {
    public var title: String {
        switch self {
        case .pending: "Waiting for approval"
        case .approved: "Approved"
        case .declined: "Declined"
        case .withdrawn: "Withdrawn"
        case .failed: "Failed"
        }
    }
}

/// A task request as the MindWheel that keeps it sends it (`factory.requests`): for the requester, or an admin there.
public struct SharedTaskRequest: Equatable, Sendable, Identifiable {
    public var request: TaskRequest
    public var mine: Bool
    public var canDecide: Bool

    public var id: String { request.id }

    public static func decode(_ v: JSONValue) -> SharedTaskRequest? {
        guard let id = v["id"]?.string, let factory = v["factory"]?.string else { return nil }
        let by = v["by"]
        var r = TaskRequest(id: id, factory: factory, factoryName: v["factoryName"]?.string ?? "",
                            by: .init(keyID: by?["id"]?.string ?? "", name: by?["name"]?.string ?? "", email: by?["email"]?.string ?? "",
                                      device: by?["device"]?.string ?? "",
                                      role: by?["role"]?.string.flatMap(MemberRole.init(rawValue:)) ?? .member),
                            titles: v["titles"]?.strings ?? [], items: (v["items"]?.array ?? []).compactMap(\.int),
                            kind: v["kind"]?.string ?? "pbi", description: v["description"]?.string, scope: v["scope"]?.string ?? "",
                            start: v["start"]?.bool ?? false,
                            at: Date(timeIntervalSince1970: v["at"]?.double ?? 0))
        r.status = v["status"]?.string.flatMap(TaskRequest.Status.init(rawValue:)) ?? .pending
        r.decidedBy = v["decidedBy"]?.string
        r.decidedAt = v["decidedAt"]?.double.map(Date.init(timeIntervalSince1970:))
        r.note = v["note"]?.string
        r.created = (v["created"]?.array ?? []).compactMap(\.int)
        r.problem = v["problem"]?.string
        return SharedTaskRequest(request: r, mine: v["mine"]?.bool ?? false, canDecide: v["canDecide"]?.bool ?? false)
    }
}

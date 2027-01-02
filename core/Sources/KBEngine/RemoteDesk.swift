import Foundation
import KBCore

/// The part of remote access that never waits for the main actor, so a phone stays connected however busy MindWheel
/// is (a factory's sessions streaming into a big window). On the transport's queue it answers `ping`, and takes in the tasks a phone hands over, and answers a
/// paired phone's `hello` or `state` that MindWheel hasn't answered within `grace` with the last answer MindWheel gave
/// (`busy: true`). Anything else (an unknown token, a guest, a desktop shell) is MindWheel's to answer. While a phone's requests wait longer
/// than `waitingAfter`, it tells the phone every `waitingEvery` (`requests.waiting`), so the phone knows the Mac has
/// them and the link is alive. Everything here is safe from any thread.
public final class RemoteDesk: @unchecked Sendable {
    public static let defaultGrace: TimeInterval = 2
    public static let defaultWaitingAfter: TimeInterval = 4
    public static let defaultWaitingEvery: TimeInterval = 5

    public let grace: TimeInterval
    public let waitingAfter: TimeInterval
    public let waitingEvery: TimeInterval

    /// Where tasks a phone hands over (`work.create` with `accept`) are kept until MindWheel has them; nil: the desk
    /// leaves them to MindWheel.
    public var spool: TaskSpool? {
        get { lock.withLock { _spool } }
        set { lock.withLock { _spool = newValue } }
    }
    private var _spool: TaskSpool?

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "mindwheel.remote.desk", qos: .userInitiated)
    private var tokenHashes: Set<String> = []
    private var hello: JSONValue?
    private var clients: [ObjectIdentifier: WeakClient] = [:]
    private var timer: DispatchSourceTimer?

    private struct WeakClient {
        weak var client: RemoteClient?
    }

    public init(grace: TimeInterval = RemoteDesk.defaultGrace, waitingAfter: TimeInterval = RemoteDesk.defaultWaitingAfter,
                waitingEvery: TimeInterval = RemoteDesk.defaultWaitingEvery) {
        self.grace = grace
        self.waitingAfter = waitingAfter
        self.waitingEvery = waitingEvery
    }

    deinit { timer?.cancel() }

    /// The paired phones, whenever they change.
    public func know(_ devices: RemoteDevices) {
        let hashes = Set(devices.devices.map(\.tokenHash))
        lock.withLock { tokenHashes = hashes }
    }

    /// What MindWheel last answered to `hello`, to answer with while it is busy.
    public func remember(hello: JSONValue) {
        lock.withLock { self.hello = hello }
    }

    public var lastHello: JSONValue? { lock.withLock { hello } }

    func knows(token: String) -> Bool {
        let h = RemoteDevices.hash(token)
        return lock.withLock { tokenHashes.contains(h) }
    }

    func opened(_ client: RemoteClient) {
        lock.withLock { clients[ObjectIdentifier(client)] = WeakClient(client: client) }
        startTimer()
    }

    func closed(_ client: RemoteClient) {
        lock.withLock { clients[ObjectIdentifier(client)] = nil }
    }

    /// A message from `client`, on the transport's queue. True when it is answered here and goes no further.
    func arrived(_ message: RemoteMessage, from client: RemoteClient) -> Bool {
        guard case .request(let id, let method, let params) = message else { return false }
        if method == "ping" {
            client.connection.sendText(RemoteServer.pongAnswer(id))
            return true
        }
        client.book.arrived(id, method: method)
        switch method {
        case "hello" where params["client"]?.string != "desktop":
            guard let token = params["token"]?.string, knows(token: token) else { return false }
            client.book.isPhone = true
            answerLater(id, client)
        case "state" where client.book.isPhone && params["fresh"]?.bool != true:
            answerLater(id, client)
        case "work.create" where client.book.isPhone && params["accept"]?.bool == true:
            takeIn(id, params, client)
        default:
            break
        }
        return false
    }

    /// Tasks handed over are safe once they are on disk, so the phone hears it got them without waiting for
    /// MindWheel, which makes them when it gets to them (`TaskIntakeCenter.accept`).
    private func takeIn(_ id: String, _ params: JSONValue, _ client: RemoteClient) {
        let count = MindWheelEngine.titles(params).count
        guard let spool, let request = params["request"]?.string, (1...TaskIntake.maxTitles).contains(count),
              spool.keep(request, params), client.book.answerHere(id) else { return }
        let result: JSONValue = ["accepted": true, "request": .string(request), "count": .number(Double(count)),
                                 "text": .string(TaskIntake.acceptedText(count))]
        client.connection.sendText(RemoteMessage.response(id: id, result: result).encoded())
    }

    /// Answers `hello` or `state` from the last answer when MindWheel hasn't within `grace`.
    private func answerLater(_ id: String, _ client: RemoteClient) {
        queue.asyncAfter(deadline: .now() + grace) { [weak self, weak client] in
            guard let self, let client, case .object(var o)? = self.lastHello, client.book.answerHere(id) else { return }
            o["busy"] = true
            client.connection.sendText(RemoteMessage.response(id: id, result: .object(o)).encoded())
        }
    }

    private func startTimer() {
        lock.withLock {
            guard timer == nil else { return }
            let t = DispatchSource.makeTimerSource(queue: queue)
            let step = min(1, max(0.05, waitingEvery / 5))
            t.schedule(deadline: .now() + step, repeating: step)
            t.setEventHandler { [weak self] in self?.tellWaiting() }
            t.resume()
            timer = t
        }
    }

    /// `requests.waiting` to each phone whose requests have waited long: `requests[]{id, method, seconds, started}`
    /// and `busy` (some haven't been started yet: MindWheel hasn't got to them).
    func tellWaiting(now: Date = Date()) {
        let live: [RemoteClient] = lock.withLock {
            clients = clients.filter { $0.value.client != nil }
            return clients.values.compactMap(\.client)
        }
        for c in live where c.book.isPhone {
            guard let overdue = c.book.overdue(now: now, after: waitingAfter, every: waitingEvery) else { continue }
            let list: [JSONValue] = overdue.map {
                ["id": .string($0.id), "method": .string($0.method), "seconds": .number($0.seconds.rounded()), "started": .bool($0.started)]
            }
            let data: JSONValue = ["requests": .array(list), "busy": .bool(overdue.contains { !$0.started })]
            c.connection.sendText(RemoteMessage.event(name: "requests.waiting", data: data).encoded())
        }
    }
}

/// One connection's requests that wait for their answers. Any thread.
public final class RequestBook: @unchecked Sendable {
    public struct Waiting: Equatable, Sendable {
        public var id: String
        public var method: String
        public var since: Date
        public var started = false
        public var seconds = 0.0
    }

    private let lock = NSLock()
    private var waiting: [String: Waiting] = [:]
    private var answeredHere: Set<String> = []
    private var told: Date?
    private var _isPhone = false

    public init() {}

    /// Said `hello` with a token of a paired phone.
    public var isPhone: Bool {
        get { lock.withLock { _isPhone } }
        set { lock.withLock { _isPhone = newValue } }
    }

    public var count: Int { lock.withLock { waiting.count } }

    func arrived(_ id: String, method: String, at date: Date = Date()) {
        lock.withLock { waiting[id] = Waiting(id: id, method: method, since: date) }
    }

    /// MindWheel began answering it.
    func started(_ id: String) {
        lock.withLock { waiting[id]?.started = true }
    }

    /// An answer goes out: false when the desk answered it already, and this one is dropped.
    func answering(_ id: String) -> Bool {
        lock.withLock {
            waiting[id] = nil
            if waiting.isEmpty { told = nil }
            return answeredHere.remove(id) == nil
        }
    }

    /// The desk answers it now, unless MindWheel did meanwhile: true when it may.
    func answerHere(_ id: String) -> Bool {
        lock.withLock {
            guard waiting.removeValue(forKey: id) != nil else { return false }
            answeredHere.insert(id)
            if waiting.isEmpty { told = nil }
            return true
        }
    }

    /// What has waited over `after`, when it is time to say so again (every `every`); nil otherwise.
    func overdue(now: Date, after: TimeInterval, every: TimeInterval) -> [Waiting]? {
        lock.withLock {
            let late = waiting.values.filter { now.timeIntervalSince($0.since) >= after }
            guard !late.isEmpty else { return nil }
            if let told, now.timeIntervalSince(told) < every { return nil }
            told = now
            return late.sorted { $0.since < $1.since }.map { w in
                var w = w
                w.seconds = now.timeIntervalSince(w.since)
                return w
            }
        }
    }
}

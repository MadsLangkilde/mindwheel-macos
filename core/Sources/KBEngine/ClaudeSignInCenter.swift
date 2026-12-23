import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import KBCore
import Observation

/// A process MindWheel talks to while it runs: what it prints as it prints it (a prompt without a newline too), and
/// what is typed into it.
public protocol InteractiveProcess: AnyObject, Sendable {
    func start(onOutput: @escaping @Sendable (String) -> Void, onExit: @escaping @Sendable (Int32) -> Void) throws
    func write(_ text: String) throws
    func terminate()
}

/// An `InteractiveProcess` on pipes, its output and errors together.
public final class PipedProcess: InteractiveProcess, @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let lock = NSLock()

    public init(executable: URL, arguments: [String], environment: [String: String]) {
        process.executableURL = executable
        process.arguments = arguments
        if !environment.isEmpty { process.environment = environment }
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
    }

    public func start(onOutput: @escaping @Sendable (String) -> Void, onExit: @escaping @Sendable (Int32) -> Void) throws {
        #if !os(Windows)
        signal(SIGPIPE, SIG_IGN)
        #endif
        let out = Pipe()
        process.standardInput = input
        process.standardOutput = out
        process.standardError = out
        out.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            guard !data.isEmpty else {
                h.readabilityHandler = nil
                return
            }
            onOutput(String(decoding: data, as: UTF8.self))
        }
        process.terminationHandler = { p in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { onExit(p.terminationStatus) }
        }
        try process.run()
    }

    public func write(_ text: String) throws {
        try lock.withLock { try input.fileHandleForWriting.write(contentsOf: Data(text.utf8)) }
    }

    public func terminate() {
        guard process.isRunning else { return }
        try? input.fileHandleForWriting.close()
        process.terminate()
    }
}

/// Claude Code's sign-in, for all of MindWheel: when a session's turn fails because the login ran out or was
/// refused, every screen shows one "Claude needs you to sign in again" item (`problem`), the factories start nothing
/// new, and the sessions it stopped say so. Signing in runs `claude auth login` here (`ClaudeLogin`) with MindWheel's
/// browser helper as its `$BROWSER`, which writes down the page it is handed (and opens it when the user is at this
/// machine). That page ends on `claude auth login`'s own listener here, so signing in in this machine's browser needs
/// nothing more; a phone shows the same page while it listens on that port itself, and hands the answer back
/// (`claude.signIn.callback`), which goes to the listener here. The page that shows a code to paste stays as the way
/// that always works. Once it worked, the sessions that failed carry on by themselves. The login stays Claude
/// Code's own (the Keychain or its credentials file), so the user's terminal `claude` is signed in again too;
/// MindWheel never sees or keeps a token.
@MainActor
@Observable
public final class ClaudeSignInCenter {
    public struct Problem: Equatable, Sendable {
        /// Claude Code's error, in a line.
        public var reason: String
        public var since: Date
    }

    /// Set while sessions fail because Claude isn't signed in.
    public private(set) var problem: Problem?
    public private(set) var login = ClaudeLogin()
    /// Where the sign-in that runs now was started: "phone", or the machine word.
    public private(set) var startedFrom: String?
    /// When the current login runs out, as Claude Code last said.
    public private(set) var expiresAt: Date?

    /// Called after the problem or the sign-in changes.
    @ObservationIgnored public var onChange: [() -> Void] = []
    /// Makes the `claude auth login` process; tests give a fake one.
    @ObservationIgnored public var makeProcess: (URL, [String], [String: String]) -> InteractiveProcess = {
        PipedProcess(executable: $0, arguments: $1, environment: $2)
    }
    /// Runs `claude auth status --json`; tests give their own answer.
    @ObservationIgnored public var readStatus: (URL, [String: String]) async -> ClaudeAuth.Status? = ClaudeSignInCenter.status
    /// Gives Claude Code's listener the sign-in page's answer (`GET`, redirects not followed): the HTTP status.
    @ObservationIgnored public var deliverCallback: (URL) async throws -> Int = ClaudeSignInCenter.deliver
    /// How long after `claude auth login` asks for the code the sign-in waits for the page it hands the browser.
    @ObservationIgnored public var browserGrace: Duration = .seconds(2)

    @ObservationIgnored unowned let engine: MindWheelEngine
    @ObservationIgnored private var process: InteractiveProcess?
    @ObservationIgnored private var cancelling = false
    /// Where the browser helper writes down the page, for the sign-in that runs.
    @ObservationIgnored private var browserPage: URL?
    @ObservationIgnored private var browserWatch: Task<Void, Never>?
    /// Chats outside the sessions (Ask, an item's chat) whose turn failed to sign in.
    @ObservationIgnored private var failedChats: [WeakChat] = []

    private struct WeakChat {
        weak var chat: ClaudeChat?
    }

    /// A browser that opens nothing, for a sign-in started from the phone when the browser helper can't be written:
    /// the page opens there, not on this machine.
    nonisolated static var quietBrowser: String? {
        #if os(Windows)
        return nil
        #else
        return "/usr/bin/true"
        #endif
    }

    /// Writes the browser helper for a sign-in: the script, and the file it writes the page into. nil on Windows,
    /// where `claude auth login` opens the PC's browser itself and the page that shows a code is the phone's way.
    private func browserHelper(open: Bool) -> (script: URL, page: URL)? {
        #if os(Windows)
        return nil
        #else
        let folder = engine.dataFile("claude-signin")
        let script = folder.appendingPathComponent("browser.sh")
        let page = folder.appendingPathComponent("page.txt")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: page)
            try ClaudeAuth.browserScript(writingTo: page.path, open: open).write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        } catch {
            return nil
        }
        return (script, page)
        #endif
    }

    init(engine: MindWheelEngine) {
        self.engine = engine
    }

    public var isNeeded: Bool { problem != nil }

    /// A chat's turn failed because Claude isn't signed in.
    func noted(_ chat: ClaudeChat, _ text: String, now: Date = Date()) {
        failedChats.removeAll { $0.chat == nil }
        if !failedChats.contains(where: { $0.chat === chat }) { failedChats.append(WeakChat(chat: chat)) }
        let reason = ClaudeAuth.shortReason(text)
        if let p = problem {
            guard p.reason != reason else { return }
            problem?.reason = reason
        } else {
            problem = Problem(reason: reason, since: now)
            if case .done = login.phase { login.reset() }
            if case .signedIn = login.phase { login.reset() }
            engine.notify(.needsYou, title: ClaudeAuth.headline(for: text),
                          body: "Sessions and factories wait until you do. Sign in from MindWheel on the \(engine.platform.machineWord) or on your phone.",
                          action: nil)
        }
        changed()
    }

    /// A chat's turn went through. In a process started after the problem, that means the login works again
    /// (signed in from a terminal, say): the sessions that failed carry on.
    func worked(_ chat: ClaudeChat) {
        guard let p = problem, !login.isRunning, let started = chat.processStarted, started > p.since else { return }
        signedIn()
    }

    /// Starts `claude auth login`. `openBrowser`: open the sign-in page in this machine's browser too (the user is
    /// at it); from the phone it opens there instead. Nothing happens while one runs.
    public func start(openBrowser: Bool, from: String) {
        guard !login.isRunning else { return }
        guard let exe = engine.claudeExecutable else {
            login.couldNotStart(engine.claudeMissingExplanation)
            changed()
            return
        }
        var env = engine.claudeEnvironment()
        let helper = browserHelper(open: openBrowser)
        if let helper {
            env["BROWSER"] = helper.script.path
        } else if !openBrowser, let quiet = Self.quietBrowser {
            env["BROWSER"] = quiet
        }
        let p = makeProcess(exe, ["auth", "login"], env)
        login.started(expectsBrowser: helper != nil)
        browserPage = helper?.page
        startedFrom = from
        cancelling = false
        process = p
        do {
            try p.start(onOutput: { [weak self] chunk in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.heard(chunk, from: p) } }
            }, onExit: { [weak self] code in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.exited(code, from: p) } }
            })
            if helper != nil { watchBrowser(for: p) }
        } catch {
            process = nil
            forgetBrowserPage()
            login.couldNotStart("Couldn't run claude auth login: \(error.localizedDescription)")
        }
        changed()
    }

    /// The sign-in page's answer, as a phone caught it on the page's own port (`code` and `state` in a query): it goes
    /// to `claude auth login`'s listener here, which finishes signing in as it does for this machine's browser.
    /// Returns once `claude auth login` said how it went, or after a while.
    public func callback(_ raw: String) async throws {
        guard process != nil, login.isRunning else {
            throw RemoteError(code: "failed", message: "No sign-in is running any more. Start signing in again.")
        }
        guard let port = login.browser?.port else {
            throw RemoteError(code: "failed", message: "This sign-in takes the code from the sign-in page instead.")
        }
        guard let query = login.callback(raw) else {
            throw RemoteError.badParams("the sign-in page's answer, for the sign-in that runs now")
        }
        changed()
        var c = URLComponents()
        c.scheme = "http"
        c.host = "127.0.0.1"
        c.port = port
        c.path = "/callback"
        c.percentEncodedQuery = query
        let status: Int
        do {
            guard let url = c.url else { throw URLError(.badURL) }
            status = try await deliverCallback(url)
        } catch {
            login.callbackFailed()
            changed()
            throw RemoteError(code: "failed", message: "Claude Code on the \(engine.platform.machineWord) didn't take the sign-in: \(error.localizedDescription)")
        }
        for _ in 0..<200 where login.phase == .finishing {
            try? await Task.sleep(for: .milliseconds(100))
        }
        if login.phase == .finishing, status >= 400 {
            login.callbackFailed()
            changed()
            throw RemoteError(code: "failed", message: "Claude Code on the \(engine.platform.machineWord) didn't take the sign-in (HTTP \(status)). Try again, or paste the code instead.")
        }
    }

    /// Waits for the page the browser helper writes down; when `claude auth login` asks for the code and the page
    /// still hasn't come after `browserGrace`, the sign-in goes on without it.
    private func watchBrowser(for p: InteractiveProcess) {
        browserWatch?.cancel()
        browserWatch = Task { [weak self] in
            let clock = ContinuousClock()
            let until = clock.now + .seconds(120)
            var askedAt: ContinuousClock.Instant?
            while clock.now < until, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, self.process === p, self.login.isRunning, self.login.browser == nil else { return }
                if let raw = self.browserPageText(), self.login.heardBrowser(raw) {
                    self.changed()
                    return
                }
                if self.login.asksForCode {
                    let at = askedAt ?? clock.now
                    askedAt = at
                    if clock.now - at >= self.browserGrace, self.login.browserMissing() { self.changed() }
                }
            }
        }
    }

    private func browserPageText() -> String? {
        guard let browserPage else { return nil }
        return try? String(contentsOf: browserPage, encoding: .utf8)
    }

    private func forgetBrowserPage() {
        browserWatch?.cancel()
        browserWatch = nil
        if let browserPage { try? FileManager.default.removeItem(at: browserPage) }
        browserPage = nil
    }

    /// The code the sign-in page showed, as the user pasted it.
    public func submit(code pasted: String) throws {
        guard let process, login.isRunning else {
            throw RemoteError(code: "failed", message: "No sign-in is waiting for a code. Start signing in again.")
        }
        guard let line = login.submit(pasted) else {
            throw RemoteError.badParams("the code from the sign-in page")
        }
        do {
            try process.write(line)
        } catch {
            cancel()
            login.couldNotStart("Couldn't give the code to claude auth login: \(error.localizedDescription)")
        }
        changed()
    }

    public func cancel() {
        guard let process, login.isRunning else { return }
        cancelling = true
        process.terminate()
    }

    /// Asks `claude auth status` whether Claude Code is signed in. Signed in while sessions wait for it (signed in
    /// another way, such as in a terminal): they carry on.
    public func check() async {
        guard !login.isRunning else { return }
        guard let exe = engine.claudeExecutable else {
            login.couldNotStart(engine.claudeMissingExplanation)
            changed()
            return
        }
        login.checking()
        changed()
        let status = await readStatus(exe, engine.claudeEnvironment())
        guard login.phase == .checking else { return }
        login.checked(status)
        if let status { expiresAt = status.expiresAt }
        if case .signedIn = login.phase, problem != nil { signedIn() } else { changed() }
    }

    /// The result was seen: the sign-in goes back to nothing running.
    public func dismissResult() {
        login.reset()
        changed()
    }

    private func heard(_ chunk: String, from p: InteractiveProcess) {
        guard process === p else { return }
        var news = false
        if login.browser == nil, let raw = browserPageText() { news = login.heardBrowser(raw) }
        if login.heard(chunk) { news = true }
        if news { changed() }
    }

    private func exited(_ code: Int32, from p: InteractiveProcess) {
        guard process === p else { return }
        process = nil
        forgetBrowserPage()
        let cancelled = cancelling
        cancelling = false
        guard !cancelled, let exe = engine.claudeExecutable else {
            login.ended(status: code, auth: nil, cancelled: cancelled)
            changed()
            return
        }
        Task { [weak self] in
            guard let self else { return }
            let status = await readStatus(exe, engine.claudeEnvironment())
            login.ended(status: code, auth: status, cancelled: false)
            if let status { expiresAt = status.expiresAt }
            if case .done = login.phase { signedIn() } else { changed() }
        }
    }

    /// Signed in: the problem is over, and what failed for it carries on.
    private func signedIn() {
        let had = problem != nil
        problem = nil
        let n = engine.sessions.resumeAfterSignIn()
        let sessionChats = engine.sessions.list.map(\.chat)
        for c in failedChats.compactMap(\.chat) where !sessionChats.contains(where: { $0 === c }) { c.signedInAgain() }
        failedChats = []
        if had {
            engine.report(n == 0 ? "Claude is signed in again." : "Claude is signed in again: \(n) session\(n == 1 ? "" : "s") carried on.")
        }
        changed()
    }

    private func changed() {
        for hook in onChange { hook() }
        let remote = engine.remote
        if !remote.connected.isEmpty || !remote.desktops.isEmpty { remote.broadcast("claude.signIn.changed", json()) }
    }

    /// `claude.signIn.get` and the `claude.signIn.changed` event, per docs/remote-api.md.
    public func json() -> JSONValue {
        var o: [String: JSONValue] = [
            "needed": .bool(problem != nil),
            "phase": .string(login.phase.name),
            "machine": .string(engine.platform.machineWord),
        ]
        if let problem {
            o["headline"] = .string(ClaudeAuth.headline(for: problem.reason))
            o["reason"] = .string(problem.reason)
            o["since"] = .number(problem.since.timeIntervalSince1970)
        }
        let waiting = engine.sessions.waitingForSignIn
        o["sessions"] = .array(waiting.map { s in
            var x: [String: JSONValue] = ["id": .string(s.id), "title": .string(s.title)]
            if let (f, _) = engine.factories.task(forSession: s.id) { x["factory"] = .string(f.name) }
            return .object(x)
        })
        if let url = login.url, login.isRunning { o["url"] = .string(url.absoluteString) }
        if let browser = login.browser, login.isRunning {
            o["browserUrl"] = .string(browser.url.absoluteString)
            o["callbackPort"] = .number(Double(browser.port))
        }
        switch login.phase {
        case .signedIn(let a), .done(let a): if !a.isEmpty { o["account"] = .string(a) }
        case .failed(let why): o["message"] = .string(why)
        default: break
        }
        if let startedFrom, login.isRunning { o["startedFrom"] = .string(startedFrom) }
        if let expiresAt { o["expiresAt"] = .number(expiresAt.timeIntervalSince1970) }
        return .object(o)
    }

    /// `GET`s Claude Code's listener without following where it sends the browser next (its own "signed in" page).
    nonisolated public static func deliver(_ url: URL) async throws -> Int {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration, delegate: StayPut(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "GET"
        let (_, response) = try await session.data(for: request)
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }

    private final class StayPut: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    /// Runs `claude auth status --json` off the main thread.
    nonisolated public static func status(claude: URL, environment: [String: String]) async -> ClaudeAuth.Status? {
        let r = await ProcessRunner().run(executable: claude, arguments: ["auth", "status", "--json"], environment: environment,
                                          stdin: nil, currentDirectory: nil)
        return ClaudeAuth.Status.decode(r.stdout)
    }

    // MARK: Remote methods

    func register(on m: RemoteMethods) {
        m.register("claude.signIn.get") { [unowned self] _, _ in json() }
        m.register("claude.signIn.start") { [unowned self] client, p in
            if case .failed = login.phase { login.reset() }
            if case .done = login.phase { login.reset() }
            start(openBrowser: p["browser"]?.bool ?? client.isDesktop, from: client.isDesktop ? engine.platform.machineWord : "phone")
            return json()
        }
        m.register("claude.signIn.code") { [unowned self] _, p in
            guard let code = p["code"]?.string else { throw RemoteError.badParams("code") }
            try submit(code: code)
            return json()
        }
        m.register("claude.signIn.callback") { [unowned self] client, p in
            guard client.guest == nil || client.guest?.isOwner == true else {
                throw RemoteError(code: "unauthorized", message: "Only the owner's own devices sign Claude in.")
            }
            guard let query = p["query"]?.string else { throw RemoteError.badParams("query") }
            try await callback(query)
            return json()
        }
        m.register("claude.signIn.cancel") { [unowned self] _, _ in
            cancel()
            return json()
        }
        m.register("claude.signIn.check") { [unowned self] _, _ in
            await check()
            return json()
        }
        m.register("claude.signIn.dismiss") { [unowned self] _, _ in
            dismissResult()
            return json()
        }
    }
}

extension SessionHub {
    /// Sessions whose last turn failed because Claude wasn't signed in.
    public var waitingForSignIn: [WorkSession] {
        loadIfNeeded()
        return list.filter { $0.chat.needsSignIn && !sessionArchived($0) }
    }

    /// After signing in again: each session that failed for it drops its process (which holds the old login) and
    /// carries on, with its failed message again when that is what failed, else a note to carry on. How many did.
    @discardableResult
    public func resumeAfterSignIn() -> Int {
        loadIfNeeded()
        var resumed = 0
        for s in list where s.chat.needsSignIn {
            s.chat.signedInAgain()
            guard !sessionArchived(s), !s.held, !s.chat.isBusy else { continue }
            if s.chat.retryItemID != nil {
                retryLast(in: s)
            } else if s.chat.items.contains(where: { $0.role == .user }) {
                send(ClaudeAuth.carryOn, in: s, display: ClaudeAuth.carryOnDisplay, from: ChatSender.app)
            } else {
                continue
            }
            resumed += 1
            remoteChanged(s)
        }
        save()
        crewChanged()
        return resumed
    }
}

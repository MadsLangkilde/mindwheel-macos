import Foundation
import KBCore
import Testing
@testable import KBEngine

/// `claude auth login` as the test says: what it prints, what it was given, and when it ends.
final class FakeLogin: InteractiveProcess, @unchecked Sendable {
    private let lock = NSLock()
    private var output: (@Sendable (String) -> Void)?
    private var exit: (@Sendable (Int32) -> Void)?
    private var _written: [String] = []
    private var _terminated = false
    var written: [String] { lock.withLock { _written } }
    var terminated: Bool { lock.withLock { _terminated } }

    func start(onOutput: @escaping @Sendable (String) -> Void, onExit: @escaping @Sendable (Int32) -> Void) throws {
        lock.withLock {
            output = onOutput
            exit = onExit
        }
    }
    func write(_ text: String) throws { lock.withLock { _written.append(text) } }
    func terminate() {
        lock.withLock { _terminated = true }
        end(143)
    }
    func say(_ text: String) { lock.withLock { output }?(text) }
    func end(_ code: Int32) { lock.withLock { exit }?(code) }
}

/// A Claude whose turns fail or go through when the test says so.
final class FailingClaude: ClaudeProcess, @unchecked Sendable {
    private let lock = NSLock()
    private var onLine: (@Sendable (String) -> Void)?
    func start(onLine: @escaping @Sendable (String) -> Void, onStderr: @escaping @Sendable (String) -> Void,
               onExit: @escaping @Sendable (Int32) -> Void) throws {
        lock.withLock { self.onLine = onLine }
    }
    func write(_ line: String) throws {}
    func terminate() {}
    func line(_ json: String) { lock.withLock { onLine }?(json) }
    func failSignIn(_ text: String) {
        line(#"{"type":"assistant","message":{"content":[{"type":"text","text":"\#(text)"}]}}"#)
        line(#"{"type":"result","subtype":"success","is_error":true,"result":"\#(text)"}"#)
    }
    func succeed() { line(#"{"type":"result","subtype":"success","is_error":false,"result":"done"}"#) }
}

@MainActor
@Suite(.serialized) struct ClaudeSignInEngineTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("kb-signin-\(UUID().uuidString)")
    let defaults = UserDefaults(suiteName: "kb-signin-\(UUID().uuidString)")!
    static let ranOut = "Failed to authenticate: this login reached its time limit and cannot be renewed. Run `claude auth login` to sign in again, or use `claude setup-token` and set CLAUDE_CODE_OAUTH_TOKEN for unattended jobs"

    func makeEngine() throws -> MindWheelEngine {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try #"{"version": 1, "projects": [{"id": "alpha", "title": "Alpha", "paths": []}]}"#
            .write(to: root.appendingPathComponent("kb.json"), atomically: true, encoding: .utf8)
        let platform = EnginePlatform(name: "macOS", machineWord: "Mac", secrets: MemorySecretStore(), transport: FakeTransport(),
                                      defaults: defaults, pluginRoot: { "/nonexistent" })
        let engine = MindWheelEngine(rootPath: root.path, platform: platform, remoteFolder: root.appendingPathComponent("remote"))
        engine.isolate(in: root.appendingPathComponent("data"))
        engine.reload()
        engine.shell = LoginShell.Resolved(environment: ["PATH": "/usr/bin"], claude: URL(fileURLWithPath: "/nonexistent/claude"), python3: nil)
        return engine
    }

    func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    func client() -> RemoteClient { RemoteClient(FakeConnection()) }

    /// A session whose message failed because Claude's login ran out, as the engine heard it.
    func failedSession(_ engine: MindWheelEngine) throws -> (WorkSession, FailingClaude) {
        let s = engine.sessions.newSession(title: "Fix the login", project: "alpha", show: false, space: .build)
        let claude = FailingClaude()
        try s.chat.start(process: claude, mode: "session")
        s.chat.send("Fix the login screen", tag: UUID().uuidString)
        return (s, claude)
    }

    @Test func aFailedSignInShowsWhatToDoOnceAndMarksTheSession() async throws {
        let engine = try makeEngine()
        let (s, claude) = try failedSession(engine)
        claude.failSignIn(Self.ranOut)
        await waitUntil { s.chat.needsSignIn }
        #expect(s.chat.needsSignIn)
        #expect(s.chat.items.filter { $0.role == .assistant }.isEmpty, "Claude Code's words aren't shown as a reply")
        let errors = s.chat.items.filter { $0.role == .error }
        #expect(errors.map(\.text) == [ClaudeAuth.sessionLine(for: Self.ranOut)])
        #expect(s.chat.retryItemID == errors.first?.id)
        // Another turn failing the same way in a row doesn't add a second line.
        s.chat.send("carry on", tag: "hidden", show: false)
        claude.failSignIn(Self.ranOut)
        try await Task.sleep(for: .milliseconds(50))
        #expect(s.chat.items.filter { $0.role == .error }.count == 1)
        let json = engine.sessionJSON(s)
        #expect(json["needsSignIn"]?.bool == true)
        #expect(json["canRetry"]?.bool == true)
    }

    @Test func aReplyThatOnlySoundsLikeASignInIsStillShown() async throws {
        let engine = try makeEngine()
        let (s, claude) = try failedSession(engine)
        claude.line(#"{"type":"assistant","message":{"content":[{"type":"text","text":"Not logged in to npm, so I used the cache."}]}}"#)
        claude.succeed()
        await waitUntil { !s.chat.isBusy }
        #expect(s.chat.items.last { $0.role == .assistant }?.text == "Not logged in to npm, so I used the cache.")
        #expect(!s.chat.needsSignIn)
    }

    @Test func signingInFromThePhoneOpensThePageThereAndCarriesTheSessionsOn() async throws {
        let engine = try makeEngine()
        let (s, claude) = try failedSession(engine)
        claude.failSignIn(Self.ranOut)
        await waitUntil { s.chat.needsSignIn }
        engine.claudeSignIn.noted(s.chat, Self.ranOut)
        #expect(engine.claudeSignIn.isNeeded)
        var status = try await engine.call("claude.signIn.get", [:], from: client())
        #expect(status["needed"]?.bool == true)
        #expect(status["headline"]?.string == "Claude needs you to sign in again")
        #expect(status["sessions"]?.array?.first?["id"]?.string == s.id)
        #expect(status["phase"]?.string == "idle")
        #expect(engine.helloResult()["claudeSignIn"]?["needed"]?.bool == true)

        let login = FakeLogin()
        var launched: (args: [String], env: [String: String])?
        engine.claudeSignIn.makeProcess = { _, args, env in
            launched = (args, env)
            return login
        }
        engine.claudeSignIn.readStatus = { _, _ in ClaudeAuth.Status(loggedIn: true, email: "me@example.com") }
        status = try await engine.call("claude.signIn.start", [:], from: client())
        #expect(launched?.args == ["auth", "login"])
        let helper = try #require(launched?.env["BROWSER"])
        #expect(helper.hasSuffix("/claude-signin/browser.sh"))
        #expect(!(try String(contentsOfFile: helper, encoding: .utf8)).contains("open"), "the Mac's browser stays shut")
        #expect(status["phase"]?.string == "starting")
        #expect(status["startedFrom"]?.string == "phone")

        try runBrowser(helper, Self.browserPage(port: 57330))
        login.say("Opening browser to sign in…\nIf the browser didn't open, visit:\nhttps://claude.ai/oauth/authorize?abc\n")
        login.say("Paste code here if prompted > ")
        await waitUntil { engine.claudeSignIn.login.phase == .waitingForCode }
        status = try await engine.call("claude.signIn.get", [:], from: client())
        #expect(status["phase"]?.string == "waitingForCode")
        #expect(status["url"]?.string == "https://claude.ai/oauth/authorize?abc")
        #expect(status["callbackPort"]?.int == 57330)
        #expect(status["browserUrl"]?.string?.contains("redirect_uri=http%3A%2F%2Flocalhost%3A57330%2Fcallback") == true)

        await #expect(throws: RemoteError.self) { _ = try await engine.call("claude.signIn.code", ["code": " "], from: client()) }
        status = try await engine.call("claude.signIn.code", ["code": " abc#def\n"], from: client())
        #expect(login.written == ["abc#def\n"])
        #expect(status["phase"]?.string == "finishing")

        login.say("Login successful.\n")
        login.end(0)
        await waitUntil { !engine.claudeSignIn.isNeeded }
        #expect(engine.claudeSignIn.login.phase == .done("me@example.com"))
        #expect(!s.chat.needsSignIn)
        #expect(s.chat.retryItemID == nil, "its failed message went again")
        status = engine.claudeSignIn.json()
        #expect(status["needed"]?.bool == false)
        #expect(status["account"]?.string == "me@example.com")
        #expect(status["sessions"]?.array?.isEmpty == true)
    }

    @Test func aRefusedCodeCanBeTriedAgainAndCancelled() async throws {
        let engine = try makeEngine()
        var logins: [FakeLogin] = []
        engine.claudeSignIn.makeProcess = { _, _, _ in
            let l = FakeLogin()
            logins.append(l)
            return l
        }
        engine.claudeSignIn.readStatus = { _, _ in ClaudeAuth.Status(loggedIn: true) }
        engine.claudeSignIn.browserGrace = .milliseconds(10)
        engine.claudeSignIn.noted(ClaudeChat(), Self.ranOut)
        engine.claudeSignIn.start(openBrowser: true, from: "Mac")
        #expect(logins.count == 1)
        logins[0].say("visit:\nhttps://claude.ai/oauth/authorize?abc\nPaste code here if prompted > ")
        await waitUntil { engine.claudeSignIn.login.phase == .waitingForCode }
        try engine.claudeSignIn.submit(code: "old")
        logins[0].say("Couldn't log in: That code wasn't accepted. Sign in again to get a new code.\n")
        logins[0].end(1)
        await waitUntil { !engine.claudeSignIn.login.isRunning && engine.claudeSignIn.login.phase != .finishing }
        #expect(engine.claudeSignIn.login.phase == .failed("That code wasn't accepted. Sign in again to get a new code."))
        #expect(engine.claudeSignIn.isNeeded)

        let again = try await engine.call("claude.signIn.start", ["browser": false], from: client())
        #expect(again["phase"]?.string == "starting")
        #expect(logins.count == 2)
        engine.claudeSignIn.cancel()
        await waitUntil { !engine.claudeSignIn.login.isRunning }
        #expect(logins[1].terminated)
        #expect(engine.claudeSignIn.login.phase == .idle)
        #expect(engine.claudeSignIn.isNeeded, "still not signed in")
    }

    static func browserPage(port: Int, state: String = "st4te") -> String {
        "https://claude.com/cai/oauth/authorize?code=true&client_id=client&response_type=code&redirect_uri=http%3A%2F%2Flocalhost%3A\(port)%2Fcallback&scope=user%3Ainference&code_challenge=ch4llenge&code_challenge_method=S256&state=\(state)"
    }

    /// Does what `claude auth login` does with its `$BROWSER`: runs it on the page.
    func runBrowser(_ helper: String, _ page: String) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = [helper, page]
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
    }

    #if canImport(Darwin)
    @Test func thePhoneFinishesTheSignInWithThePagesAnswer() async throws {
        let engine = try makeEngine()
        let (s, claude) = try failedSession(engine)
        claude.failSignIn(Self.ranOut)
        await waitUntil { s.chat.needsSignIn }
        engine.claudeSignIn.noted(s.chat, Self.ranOut)
        let login = FakeLogin()
        var helper = ""
        engine.claudeSignIn.makeProcess = { _, _, env in
            helper = env["BROWSER"] ?? ""
            return login
        }
        engine.claudeSignIn.readStatus = { _, _ in ClaudeAuth.Status(loggedIn: true, email: "me@example.com") }
        let listener = try FakeCallbackListener(answer: "HTTP/1.1 302 Found\r\nLocation: https://example.com/signed-in\r\nContent-Length: 0\r\nConnection: close\r\n\r\n") {
            login.say("Login successful.\n")
            login.end(0)
        }
        defer { listener.stop() }
        _ = try await engine.call("claude.signIn.start", [:], from: client())
        try runBrowser(helper, Self.browserPage(port: listener.port))
        login.say("If the browser didn't open, visit:\nhttps://claude.ai/oauth/authorize?abc\nPaste code here if prompted > ")
        await waitUntil { engine.claudeSignIn.login.phase == .waitingForCode }
        #expect(engine.claudeSignIn.json()["callbackPort"]?.int == listener.port)

        await #expect(throws: RemoteError.self, "another sign-in's answer") {
            _ = try await engine.call("claude.signIn.callback", ["query": "code=abc&state=old"], from: client())
        }
        let guest = client()
        guest.guest = NetworkGuest(keyID: "k", name: "Someone", email: "", status: .approved)
        await #expect(throws: RemoteError.self, "only the owner's devices") {
            _ = try await engine.call("claude.signIn.callback", ["query": "code=abc&state=st4te"], from: guest)
        }
        #expect(engine.claudeSignIn.login.phase == .waitingForCode)
        #expect(listener.requestLine == nil)

        let status = try await engine.call("claude.signIn.callback", ["query": "code=abc-123&state=st4te&extra=1"], from: client())
        #expect(listener.requestLine == "GET /callback?code=abc-123&state=st4te HTTP/1.1")
        #expect(status["phase"]?.string == "done", "it answers once claude auth login said how it went")
        #expect(status["needed"]?.bool == false)
        #expect(login.written.isEmpty, "no code was typed")
        #expect(!s.chat.needsSignIn)
        #expect(!FileManager.default.fileExists(atPath: URL(fileURLWithPath: helper).deletingLastPathComponent().appendingPathComponent("page.txt").path))
    }

    @Test func theAnswerGoesToClaudeCodesListenerWithoutFollowingItsRedirect() async throws {
        let listener = try FakeCallbackListener(answer: "HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:9/never\r\nContent-Length: 0\r\nConnection: close\r\n\r\n") {}
        defer { listener.stop() }
        let status = try await ClaudeSignInCenter.deliver(URL(string: "http://127.0.0.1:\(listener.port)/callback?code=a&state=b")!)
        #expect(status == 302)
        #expect(listener.requestLine == "GET /callback?code=a&state=b HTTP/1.1")
    }
    #endif

    @Test func aListenerThatIsGoneLeavesTheCodeToPaste() async throws {
        let engine = try makeEngine()
        let login = FakeLogin()
        var helper = ""
        engine.claudeSignIn.makeProcess = { _, _, env in
            helper = env["BROWSER"] ?? ""
            return login
        }
        engine.claudeSignIn.deliverCallback = { _ in throw URLError(.cannotConnectToHost) }
        engine.claudeSignIn.noted(ClaudeChat(), Self.ranOut)
        _ = try await engine.call("claude.signIn.start", [:], from: client())
        await #expect(throws: RemoteError.self, "no browser page yet") {
            _ = try await engine.call("claude.signIn.callback", ["query": "code=abc&state=st4te"], from: client())
        }
        try runBrowser(helper, Self.browserPage(port: 9))
        login.say("visit:\nhttps://claude.ai/oauth/authorize?abc\nPaste code here if prompted > ")
        await waitUntil { engine.claudeSignIn.login.phase == .waitingForCode }
        await #expect(throws: RemoteError.self) {
            _ = try await engine.call("claude.signIn.callback", ["query": "code=abc&state=st4te"], from: client())
        }
        #expect(engine.claudeSignIn.login.phase == .waitingForCode)
        _ = try await engine.call("claude.signIn.code", ["code": "abc#st4te"], from: client())
        #expect(login.written == ["abc#st4te\n"])
        engine.claudeSignIn.cancel()
        await waitUntil { !engine.claudeSignIn.login.isRunning }
    }

    @Test func withoutTheBrowserPageItGoesOnWithTheCode() async throws {
        let engine = try makeEngine()
        let login = FakeLogin()
        engine.claudeSignIn.makeProcess = { _, _, _ in login }
        engine.claudeSignIn.browserGrace = .milliseconds(10)
        engine.claudeSignIn.start(openBrowser: false, from: "phone")
        login.say("visit:\nhttps://claude.ai/oauth/authorize?abc\nPaste code here if prompted > ")
        #expect(engine.claudeSignIn.login.phase == .starting, "waits a moment for the browser page")
        await waitUntil { engine.claudeSignIn.login.phase == .waitingForCode }
        #expect(engine.claudeSignIn.login.phase == .waitingForCode)
        #expect(engine.claudeSignIn.json()["callbackPort"] == nil)
        await #expect(throws: RemoteError.self) {
            _ = try await engine.call("claude.signIn.callback", ["query": "code=abc&state=st4te"], from: client())
        }
        engine.claudeSignIn.cancel()
        await waitUntil { !engine.claudeSignIn.login.isRunning }
    }

    @Test func signedInElsewhereTheSessionsCarryOn() async throws {
        let engine = try makeEngine()
        let (s, claude) = try failedSession(engine)
        claude.failSignIn(Self.ranOut)
        await waitUntil { s.chat.needsSignIn }
        engine.claudeSignIn.noted(s.chat, Self.ranOut)
        engine.claudeSignIn.readStatus = { _, _ in ClaudeAuth.Status(loggedIn: false) }
        await engine.claudeSignIn.check()
        #expect(engine.claudeSignIn.login.phase == .signedOut)
        #expect(engine.claudeSignIn.isNeeded)

        engine.claudeSignIn.readStatus = { _, _ in ClaudeAuth.Status(loggedIn: true, email: "me@example.com") }
        let status = try await engine.call("claude.signIn.check", [:], from: client())
        #expect(status["needed"]?.bool == false)
        #expect(status["phase"]?.string == "signedIn")
        #expect(!s.chat.needsSignIn)
    }

    @Test func aTurnThatGoesThroughInAFreshProcessEndsIt() async throws {
        let engine = try makeEngine()
        let old = ClaudeChat()
        try old.start(process: FailingClaude(), mode: "session")
        try await Task.sleep(for: .milliseconds(10))
        engine.claudeSignIn.noted(ClaudeChat(), Self.ranOut)
        engine.claudeSignIn.worked(old)
        #expect(engine.claudeSignIn.isNeeded, "a process from before the problem may still hold an old token")
        let fresh = ClaudeChat()
        try fresh.start(process: FailingClaude(), mode: "session")
        engine.claudeSignIn.worked(fresh)
        #expect(!engine.claudeSignIn.isNeeded)
    }
}

#if canImport(Darwin)
/// `claude auth login`'s listener for one request, on a free port on 127.0.0.1: what was asked, and a set answer.
final class FakeCallbackListener: @unchecked Sendable {
    let port: Int
    private let fd: Int32
    private let lock = NSLock()
    private var line: String?
    var requestLine: String? { lock.withLock { line } }

    struct Failed: Error {}

    init(answer: String, onRequest: @escaping @Sendable () -> Void) throws {
        let server = socket(AF_INET, SOCK_STREAM, 0)
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(server, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard server >= 0, bound == 0, listen(server, 4) == 0 else { throw Failed() }
        var got = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &got) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(server, $0, &len) } }
        fd = server
        port = Int(UInt16(bigEndian: got.sin_port))
        Thread.detachNewThread { [weak self] in
            let c = accept(server, nil, nil)
            guard c >= 0 else { return }
            var buffer = [UInt8](repeating: 0, count: 8192)
            let n = read(c, &buffer, buffer.count)
            let head = String(decoding: buffer.prefix(max(0, n)), as: UTF8.self)
            self?.lock.withLock { self?.line = head.components(separatedBy: "\r\n").first }
            onRequest()
            Thread.sleep(forTimeInterval: 0.3)
            _ = answer.withCString { write(c, $0, strlen($0)) }
            Darwin.close(c)
        }
    }

    func stop() { Darwin.close(fd) }
}
#endif

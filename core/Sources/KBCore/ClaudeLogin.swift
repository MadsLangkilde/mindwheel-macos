import Foundation

/// Signing Claude Code in from MindWheel, on any screen: `claude auth login` runs on the machine MindWheel runs on.
/// It hands its browser a sign-in page that ends on its own listener on this machine (`browser`), so signing in on
/// this machine needs no code; a phone listens on the same port while it shows that page and hands the answer back
/// (`callbackQuery`). It also prints a page that ends on a code (`url`) and waits for that code on its input, which
/// works from any device.
public struct ClaudeLogin: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        /// Nothing runs, and nothing is known yet.
        case idle
        /// Asking `claude auth status` whether Claude Code is signed in.
        case checking
        /// `claude auth status` says it is signed in (the account), and the login hasn't run out.
        case signedIn(String)
        /// `claude auth status` says it isn't, or its login has run out.
        case signedOut
        /// `claude auth login` started; its sign-in page isn't known yet.
        case starting
        /// The sign-in pages are known: sign in on one (`browser` needs nothing more; `url` shows a code to paste).
        case waitingForCode
        /// The code, or the sign-in page's answer, went to `claude auth login`, which checks it.
        case finishing
        /// Signed in (the account).
        case done(String)
        /// It didn't work: why, in a sentence.
        case failed(String)

        /// The name the remote API uses.
        public var name: String {
            switch self {
            case .idle: "idle"
            case .checking: "checking"
            case .signedIn: "signedIn"
            case .signedOut: "signedOut"
            case .starting: "starting"
            case .waitingForCode: "waitingForCode"
            case .finishing: "finishing"
            case .done: "done"
            case .failed: "failed"
            }
        }

        /// `claude auth login` runs.
        public var isRunning: Bool { [.starting, .waitingForCode, .finishing].contains(self) }
    }

    public private(set) var phase: Phase = .idle
    /// The page that ends on a code, once `claude auth login` printed it.
    public private(set) var url: URL?
    /// The page `claude auth login` handed its browser, once MindWheel's helper wrote it down.
    public private(set) var browser: ClaudeAuth.BrowserSignIn?
    /// The browser page is on its way: the sign-in waits for it before it says the pages are known.
    private var expectsBrowser = false
    /// What `claude auth login` printed so far.
    public private(set) var output = ""

    public init() {}

    public var isRunning: Bool { phase.isRunning }

    public mutating func checking() {
        guard !isRunning else { return }
        phase = .checking
    }

    /// What `claude auth status` said; nil when it couldn't be asked.
    public mutating func checked(_ status: ClaudeAuth.Status?, now: Date = Date()) {
        guard phase == .checking else { return }
        guard let status else {
            phase = .failed("Couldn't ask Claude Code whether it is signed in.")
            return
        }
        phase = status.works(now: now) ? .signedIn(status.account) : .signedOut
    }

    /// `claude auth login` started. `expectsBrowser`: it was given MindWheel's browser helper, so the page it hands
    /// the browser comes too (`heardBrowser`, or `browserMissing` when it doesn't).
    public mutating func started(expectsBrowser: Bool = false) {
        phase = .starting
        url = nil
        browser = nil
        output = ""
        self.expectsBrowser = expectsBrowser
    }

    /// `claude auth login` asks for the code from the sign-in page.
    public var asksForCode: Bool { ClaudeAuth.asksForCode(output) }

    /// Output from `claude auth login`. True when the phase changed (the page is known).
    @discardableResult
    public mutating func heard(_ chunk: String) -> Bool {
        guard isRunning else { return false }
        output += chunk
        if url == nil, let found = ClaudeAuth.signInURL(in: output) { url = found }
        return advance()
    }

    /// What MindWheel's browser helper wrote down. True when it was the sign-in page, new for this sign-in.
    @discardableResult
    public mutating func heardBrowser(_ raw: String) -> Bool {
        guard isRunning, browser == nil, let found = ClaudeAuth.browserSignIn(raw) else { return false }
        browser = found
        _ = advance()
        return true
    }

    /// The browser page didn't come: the sign-in goes on with the page that shows a code. True when the phase changed.
    @discardableResult
    public mutating func browserMissing() -> Bool {
        guard expectsBrowser else { return false }
        expectsBrowser = false
        return advance()
    }

    private mutating func advance() -> Bool {
        guard phase == .starting, url != nil, asksForCode, browser != nil || !expectsBrowser else { return false }
        phase = .waitingForCode
        return true
    }

    /// The sign-in page's answer, caught on another device, for Claude Code's listener: the query to send it, and the
    /// phase goes `finishing`. nil when no browser page waits for an answer or it isn't this sign-in's.
    public mutating func callback(_ raw: String) -> String? {
        guard phase == .starting || phase == .waitingForCode, let browser,
              let query = ClaudeAuth.callbackQuery(raw, state: browser.state) else { return nil }
        phase = .finishing
        return query
    }

    /// Claude Code's listener couldn't be given the answer: back to waiting, and the code still works.
    public mutating func callbackFailed() {
        guard phase == .finishing else { return }
        phase = url == nil ? .starting : .waitingForCode
    }

    /// The code to send to `claude auth login`, with the newline that ends it; nil when nothing waits for one or
    /// the paste holds no code.
    public mutating func submit(_ pasted: String) -> String? {
        guard phase == .waitingForCode || phase == .starting, let code = ClaudeAuth.cleanCode(pasted) else { return nil }
        phase = .finishing
        return code + "\n"
    }

    /// `claude auth login` ended: with its exit status, what `claude auth status` said after, and whether the user
    /// stopped it.
    public mutating func ended(status code: Int32, auth: ClaudeAuth.Status?, cancelled: Bool, now: Date = Date()) {
        guard isRunning else { return }
        if cancelled {
            phase = .idle
            return
        }
        let worked = ClaudeAuth.succeeded(output) || (code == 0 && auth?.loggedIn == true)
        if worked {
            phase = .done(auth?.account ?? "")
            return
        }
        if let why = ClaudeAuth.loginFailure(in: output) {
            phase = .failed(why)
        } else {
            let tail = ClaudeAuth.plainText(output).trimmingCharacters(in: .whitespacesAndNewlines)
            let last = tail.components(separatedBy: .newlines).last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            phase = .failed(code == 0 ? "Claude Code didn't say it signed in." : last.map { String($0.suffix(300)) }
                            ?? "claude auth login stopped with code \(code).")
        }
    }

    /// `claude auth login` couldn't be started.
    public mutating func couldNotStart(_ why: String) {
        phase = .failed(why)
    }

    /// The result was shown; back to nothing running.
    public mutating func reset() {
        guard !isRunning else { return }
        phase = .idle
        url = nil
        browser = nil
        output = ""
    }
}

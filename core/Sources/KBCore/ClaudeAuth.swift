import Foundation

/// Claude Code's sign-in, as the app sees it: telling a sign-in failure from other errors, and reading what
/// `claude auth login` and `claude auth status --json` print.
public enum ClaudeAuth {
    /// What Claude Code says when its login is missing, expired or refused. A 403 from Cloudflare in front
    /// of the API comes out as "Failed to authenticate" too, and signing in again is what clears it.
    static let signInPhrases = [
        "failed to authenticate", "please run /login", "invalid api key", "oauth token has expired",
        "oauth token revoked", "authentication_error", "not logged in", "api error: 401", "invalid bearer token",
        "token has been revoked", "login expired", "/login to sign in", "reached its time limit", "cannot be renewed",
        "claude auth login",
    ]

    public static func isSignInProblem(_ text: String) -> Bool {
        let t = text.lowercased()
        return signInPhrases.contains { t.contains($0) }
    }

    /// How Claude Code's own message about a refused sign-in starts, when it writes one as the turn's reply
    /// before the error result says the same.
    static let signInMessageStarts = [
        "failed to authenticate", "invalid api key", "oauth token has expired", "oauth token revoked", "not logged in",
        "login reached its time limit", "your login expired", "please run /login", "api error: 401",
    ]

    /// Claude Code's message about a refused sign-in, short and nothing else: not a reply that only mentions one.
    public static func isSignInMessage(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard t.count < 400 else { return false }
        return signInMessageStarts.contains { t.hasPrefix($0) }
    }

    /// The login reached its time limit or expired, as opposed to being refused (a revoked token, a network that
    /// blocks the sign-in with a Cloudflare page).
    public static func ranOut(_ text: String) -> Bool {
        let t = text.lowercased()
        return ["time limit", "expired", "cannot be renewed", "not logged in", "please run /login"].contains { t.contains($0) }
    }

    /// What a session shows in place of Claude Code's error when its sign-in failed: the same on every screen,
    /// with what to do about it.
    public static func sessionLine(for text: String) -> String {
        let after = "Sign in again from MindWheel and it carries on by itself."
        if ranOut(text) { return "Claude's sign-in has run out, so this didn't run. \(after)" }
        return "Claude refused MindWheel's sign-in (\(shortReason(text).trimmingCharacters(in: CharacterSet(charactersIn: ".")))), so this didn't run. \(after)"
    }

    /// What a session that failed to sign in is told once Claude is signed in again, when it wasn't the user's
    /// message that failed (that one goes again instead).
    public static let carryOn = "Claude wasn't signed in, so your last turn didn't run. It is signed in again now: carry on where you were."
    public static let carryOnDisplay = "Carry on: Claude is signed in again"

    /// The headline for the one sign-in item every screen shows.
    public static func headline(for text: String?) -> String {
        guard let text, !ranOut(text) else { return "Claude needs you to sign in again" }
        return "Claude refused MindWheel's sign-in"
    }

    /// The error in a line for a banner: the first line, without the HTML title Cloudflare adds.
    public static func shortReason(_ text: String) -> String {
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        let trimmed = first.trimmingCharacters(in: .whitespaces)
        return trimmed.count > 140 ? String(trimmed.prefix(137)) + "…" : trimmed
    }

    /// Terminal escapes (colours, and the OSC 8 hyperlinks the CLI wraps links in) removed.
    public static func plainText(_ s: String) -> String {
        var out = ""
        var it = s.unicodeScalars.makeIterator()
        while let c = it.next() {
            guard c == "\u{1B}" else { out.unicodeScalars.append(c); continue }
            guard let kind = it.next() else { break }
            if kind == "[" {
                while let n = it.next(), !(0x40...0x7E).contains(n.value) {}
            } else if kind == "]" {
                // Runs to BEL or ESC \.
                while let n = it.next() {
                    if n == "\u{07}" { break }
                    if n == "\u{1B}" { _ = it.next(); break }
                }
            }
        }
        return out
    }

    /// The sign-in page `claude auth login` prints for when the browser didn't open: on the line that says
    /// "visit:" or the one after it. That page ends on a code to paste back, so it works from another device.
    public static func signInURL(in output: String) -> URL? {
        let text = plainText(output)
        let lines = text.components(separatedBy: .newlines)
        var preferred: [String] = []
        if let i = lines.firstIndex(where: { $0.contains("visit:") || $0.contains("Sign in at:") || $0.contains("Use the URL") }) {
            preferred = Array(lines[i..<min(lines.count, i + 3)])
        }
        for line in preferred + lines {
            if let r = line.range(of: "https://") {
                let raw = line[r.lowerBound...].prefix { !$0.isWhitespace }
                if let url = URL(string: String(raw)) { return url }
            }
        }
        return nil
    }

    /// The page `claude auth login` hands the browser. It ends on Claude Code's own listener on this machine
    /// (`redirect_uri` `http://localhost:<port>/callback`), so signing in there needs no code; the listener takes the
    /// answer only with the `state` the page was given. A phone that listens on the same port while it shows the page
    /// catches that answer and hands it back here (`callbackQuery`).
    public struct BrowserSignIn: Equatable, Sendable {
        public var url: URL
        public var port: Int
        public var state: String
    }

    /// What `claude auth login` gave its `$BROWSER`, as MindWheel's helper wrote it down; nil when it isn't that page.
    public static func browserSignIn(_ raw: String) -> BrowserSignIn? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("https://"), !t.contains(where: \.isWhitespace), let c = URLComponents(string: t), let url = c.url,
              let items = c.queryItems,
              let state = items.first(where: { $0.name == "state" })?.value, !state.isEmpty,
              let redirect = items.first(where: { $0.name == "redirect_uri" })?.value,
              let r = URLComponents(string: redirect), r.scheme == "http", ["localhost", "127.0.0.1"].contains(r.host ?? ""),
              let port = r.port, (1...65535).contains(port), r.path == "/callback"
        else { return nil }
        return BrowserSignIn(url: url, port: port, state: state)
    }

    /// What the sign-in page sent to `http://localhost:<port>/callback`, caught on another device, made ready for
    /// Claude Code's listener: only `code`, `state` and the page's `error` fields, and only with this sign-in's
    /// `state` and a `code` or an `error`. A whole callback address works as well as its query. nil otherwise.
    public static func callbackQuery(_ raw: String, state: String) -> String? {
        var q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let i = q.firstIndex(of: "?") { q = String(q[q.index(after: i)...]) }
        guard !q.isEmpty, q.count <= 8192, !state.isEmpty, let parsed = URLComponents(string: "http://localhost/callback?" + q),
              let items = parsed.queryItems, items.first(where: { $0.name == "state" })?.value == state,
              items.contains(where: { ["code", "error"].contains($0.name) && !($0.value ?? "").isEmpty })
        else { return nil }
        let kept = ["code", "state", "error", "error_description", "error_uri"].compactMap { name in
            items.first { $0.name == name }
        }
        var c = URLComponents()
        c.queryItems = kept
        return c.percentEncodedQuery
    }

    /// The `$BROWSER` MindWheel gives `claude auth login`: writes the page it is handed into `file` (whole, through a
    /// file next to it), and opens it in this machine's browser too when `open`.
    public static func browserScript(writingTo file: String, open: Bool) -> String {
        func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        var lines = [
            "#!/bin/sh",
            "printf '%s\\n' \"$1\" > \(quote(file + ".part")) && mv -f \(quote(file + ".part")) \(quote(file))",
        ]
        if open { lines.append("exec /usr/bin/open \"$1\"") }
        return lines.joined(separator: "\n") + "\n"
    }

    public static func succeeded(_ output: String) -> Bool {
        plainText(output).contains("Login successful")
    }

    /// `claude auth login` waits for the code from the sign-in page.
    public static func asksForCode(_ output: String) -> Bool {
        plainText(output).contains("Paste code here")
    }

    /// Why `claude auth login` gave up, in its own words: "That code wasn't accepted. It may be incomplete, …".
    public static func loginFailure(in output: String) -> String? {
        let lines = plainText(output).components(separatedBy: .newlines)
        for marker in ["Couldn't log in:", "OAuth error:", "Login failed:", "Error:"] {
            for line in lines.reversed() {
                guard let r = line.range(of: marker) else { continue }
                let rest = line[r.upperBound...].trimmingCharacters(in: .whitespaces)
                if rest.hasPrefix("Request failed with status code") {
                    return "Claude didn't accept that sign-in (\(rest.lowercased())). Sign in again: each sign-in page works once."
                }
                if !rest.isEmpty { return rest }
            }
        }
        return nil
    }

    /// The code as the user pasted it, ready for `claude auth login`: trimmed and on one line. The page shows it as
    /// `code#state`; pasting the page's own address (`…/callback?code=…&state=…`) works too. nil when there is none.
    public static func cleanCode(_ pasted: String) -> String? {
        let t = pasted.components(separatedBy: .whitespacesAndNewlines).joined()
        guard !t.isEmpty else { return nil }
        if t.hasPrefix("http"), let c = URLComponents(string: t), let code = c.queryItems?.first(where: { $0.name == "code" })?.value,
           !code.isEmpty {
            let state = c.queryItems?.first { $0.name == "state" }?.value ?? ""
            return state.isEmpty ? code : "\(code)#\(state)"
        }
        return t
    }

    /// `claude auth status --json`.
    public struct Status: Decodable, Equatable, Sendable {
        public var loggedIn: Bool
        public var email: String?
        public var orgName: String?
        public var loginExpiresAt: String?

        public init(loggedIn: Bool, email: String? = nil, orgName: String? = nil, loginExpiresAt: String? = nil) {
            self.loggedIn = loggedIn
            self.email = email
            self.orgName = orgName
            self.loginExpiresAt = loginExpiresAt
        }

        public static func decode(_ json: String) -> Status? {
            let start = json.firstIndex(of: "{").map { String(json[$0...]) } ?? json
            return try? JSONDecoder().decode(Status.self, from: Data(start.utf8))
        }

        /// "you@example.com (Org)".
        public var account: String {
            [email, orgName.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
        }

        /// When this login stops working and must be signed in again, when Claude Code says.
        public var expiresAt: Date? {
            guard let s = loginExpiresAt, !s.isEmpty else { return nil }
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = f.date(from: s) { return d }
            f.formatOptions = [.withInternetDateTime]
            return f.date(from: s)
        }

        /// Signed in, and the login hasn't run out.
        public func works(now: Date = Date()) -> Bool {
            loggedIn && (expiresAt.map { $0 > now } ?? true)
        }
    }
}

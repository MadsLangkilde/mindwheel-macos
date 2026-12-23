import Foundation
import Testing
@testable import KBCore

@Suite struct ClaudeAuthTests {
    @Test func recognisesSignInFailures() {
        #expect(ClaudeAuth.isSignInProblem("Failed to authenticate. API Error: 403 Attention Required! | Cloudflare"))
        #expect(ClaudeAuth.isSignInProblem("API Error: 401 Invalid API key · Please run /login"))
        #expect(ClaudeAuth.isSignInProblem("OAuth token has expired. Please obtain a new token or refresh your existing token."))
        #expect(ClaudeAuth.isSignInProblem("{\"type\":\"error\",\"error\":{\"type\":\"authentication_error\"}}"))
        #expect(!ClaudeAuth.isSignInProblem("API Error: 529 Overloaded"))
        #expect(!ClaudeAuth.isSignInProblem("The build failed: 3 tests failing"))
    }

    @Test func readsTheSignInLinkThroughHyperlinkEscapes() {
        let link = "https://claude.com/cai/oauth/authorize?code=true&state=abc"
        let osc = "\u{1B}]8;;\(link)\u{07}\(link)\u{1B}]8;;\u{07}"
        let out = "Opening browser to sign in…\nIf the browser didn't open, visit: \(osc)\nPaste code here if prompted > "
        #expect(ClaudeAuth.signInURL(in: out)?.absoluteString == link)
        #expect(ClaudeAuth.signInURL(in: "Opening browser to sign in…\n") == nil)
        #expect(ClaudeAuth.plainText("\u{1B}[32mLogin successful.\u{1B}[0m") == "Login successful.")
        #expect(ClaudeAuth.succeeded("Paste code here if prompted > Login successful.\n"))
    }

    @Test func decodesStatus() {
        let s = ClaudeAuth.Status.decode("""
        {"loggedIn": true, "authMethod": "claude.ai", "email": "a@b.dk", "orgName": "Org", "loginExpiresAt": "2026-12-11T23:35:03.528Z"}
        """)
        #expect(s?.loggedIn == true)
        #expect(s?.account == "a@b.dk (Org)")
        #expect(ClaudeAuth.Status.decode("{\"loggedIn\": false}")?.loggedIn == false)
        #expect(ClaudeAuth.Status.decode("not json") == nil)
    }

    @Test func recognisesALoginThatRanOut() {
        let raw = "Failed to authenticate: this login reached its time limit and cannot be renewed. Run `claude auth login` to sign in again, or use `claude setup-token` and set CLAUDE_CODE_OAUTH_TOKEN for unattended jobs"
        #expect(ClaudeAuth.isSignInProblem(raw))
        #expect(ClaudeAuth.isSignInProblem("Login reached its time limit · Please run /login"))
        #expect(ClaudeAuth.isSignInMessage(raw))
        #expect(ClaudeAuth.ranOut(raw))
        #expect(ClaudeAuth.sessionLine(for: raw) == "Claude's sign-in has run out, so this didn't run. Sign in again from MindWheel and it carries on by itself.")
        #expect(ClaudeAuth.headline(for: raw) == "Claude needs you to sign in again")
        #expect(!ClaudeAuth.isSignInMessage("Not logged in to the tracker yet, so I read the backlog file instead. " + String(repeating: "More. ", count: 80)))
        #expect(!ClaudeAuth.isSignInMessage("I fixed the login screen: it failed to authenticate before."))
    }

    @Test func aRefusedSignInSaysWhy() {
        let raw = "Failed to authenticate. API Error: 403 Attention Required! | Cloudflare\n<html>…"
        #expect(!ClaudeAuth.ranOut(raw))
        #expect(ClaudeAuth.sessionLine(for: raw).hasPrefix("Claude refused MindWheel's sign-in (Failed to authenticate. API Error: 403 Attention Required! | Cloudflare), so this didn't run."))
        #expect(ClaudeAuth.headline(for: raw) == "Claude refused MindWheel's sign-in")
    }

    @Test func readsWhatAuthLoginPrintsWithoutATerminal() {
        // As `claude auth login` 2.1 prints it on pipes: the page on the line after "visit:", then the prompt.
        let out = "Opening browser to sign in…\nIf the browser didn't open, visit:\nhttps://claude.ai/oauth/authorize?z-MdsUv\nPaste code here if prompted > "
        #expect(ClaudeAuth.signInURL(in: out)?.absoluteString == "https://claude.ai/oauth/authorize?z-MdsUv")
        #expect(ClaudeAuth.asksForCode(out))
        #expect(!ClaudeAuth.asksForCode("Opening browser to sign in…\n"))
        let refused = out + "Couldn't log in: That code wasn't accepted. It may be incomplete, expired, already used, or from an earlier sign-in attempt. Sign in again to get a new code.\n"
        #expect(ClaudeAuth.loginFailure(in: refused)?.hasPrefix("That code wasn't accepted.") == true)
        #expect(ClaudeAuth.loginFailure(in: out) == nil)
        #expect(ClaudeAuth.loginFailure(in: "\u{1B}[31m✘ OAuth error: Request failed\u{1B}[39m") == "Request failed")
        // As 2.1.352 says it when the sign-in page's answer didn't work.
        #expect(ClaudeAuth.loginFailure(in: out + "Couldn't log in: Request failed with status code 400\n")
                == "Claude didn't accept that sign-in (request failed with status code 400). Sign in again: each sign-in page works once.")
    }

    @Test func cleansThePastedCode() {
        #expect(ClaudeAuth.cleanCode("  abc123#state456 \n") == "abc123#state456")
        #expect(ClaudeAuth.cleanCode("abc\n123#st ate") == "abc123#state")
        #expect(ClaudeAuth.cleanCode("https://platform.claude.com/oauth/code/callback?code=abc&state=xyz") == "abc#xyz")
        #expect(ClaudeAuth.cleanCode("https://platform.claude.com/oauth/code/callback?code=abc") == "abc")
        #expect(ClaudeAuth.cleanCode(" \n ") == nil)
    }

    @Test func aLoginThatRanOutDoesntWork() {
        let now = Date(timeIntervalSince1970: 1_797_100_000)
        let s = ClaudeAuth.Status(loggedIn: true, email: "a@b.dk", loginExpiresAt: "2026-12-11T23:35:03.528Z")
        #expect(abs((s.expiresAt?.timeIntervalSince1970 ?? 0) - 1_797_032_103.528) < 0.01)
        #expect(!s.works(now: now))
        #expect(s.works(now: Date(timeIntervalSince1970: 1_797_000_000)))
        #expect(ClaudeAuth.Status(loggedIn: true, loginExpiresAt: "2026-12-11T23:35:03Z").expiresAt != nil)
        #expect(ClaudeAuth.Status(loggedIn: true).works(now: now))
        #expect(!ClaudeAuth.Status(loggedIn: false).works(now: now))
    }

    @Test func shortReasonIsTheFirstLine() {
        #expect(ClaudeAuth.shortReason("Failed to authenticate. API Error: 403\n<html>…") == "Failed to authenticate. API Error: 403")
    }
}

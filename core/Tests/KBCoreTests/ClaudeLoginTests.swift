import Foundation
import Testing
@testable import KBCore

@Suite struct ClaudeLoginTests {
    let page = "Opening browser to sign in…\nIf the browser didn't open, visit:\nhttps://claude.ai/oauth/authorize?abc\n"

    @Test func waitsForTheCodeOnceThePageIsKnownAndSignsIn() {
        var l = ClaudeLogin()
        l.started()
        #expect(l.phase == .starting && l.isRunning)
        let first = l.heard("Opening browser to sign in…\nIf the browser didn't open, visit:\n")
        let second = l.heard("https://claude.ai/oauth/authorize?abc\n")
        #expect(!first && !second)
        #expect(l.phase == .starting)
        let prompted = l.heard("Paste code here if prompted > ")
        #expect(prompted)
        #expect(l.phase == .waitingForCode)
        #expect(l.url?.absoluteString == "https://claude.ai/oauth/authorize?abc")
        let empty = l.submit("  \n ")
        #expect(empty == nil)
        #expect(l.phase == .waitingForCode)
        let line = l.submit(" code#state\n")
        #expect(line == "code#state\n")
        #expect(l.phase == .finishing)
        l.heard("Login successful.\n")
        l.ended(status: 0, auth: ClaudeAuth.Status(loggedIn: true, email: "me@example.com"), cancelled: false)
        #expect(l.phase == .done("me@example.com"))
        #expect(!l.isRunning)
        l.reset()
        #expect(l.phase == .idle && l.url == nil)
    }

    @Test func aRefusedCodeSaysWhyInClaudeCodesWords() {
        var l = ClaudeLogin()
        l.started()
        l.heard(page + "Paste code here if prompted > ")
        _ = l.submit("wrong")
        l.heard("Couldn't log in: That code wasn't accepted. It may be incomplete, expired, already used, or from an earlier sign-in attempt. Sign in again to get a new code.\n")
        // The old login is still there, so `auth status` may say signed in: the exit status and the words decide.
        l.ended(status: 1, auth: ClaudeAuth.Status(loggedIn: true), cancelled: false)
        guard case .failed(let why) = l.phase else { Issue.record("not failed: \(l.phase)"); return }
        #expect(why.hasPrefix("That code wasn't accepted."))
    }

    @Test func signingInInTheBrowserFinishesWithoutACode() {
        var l = ClaudeLogin()
        l.started()
        l.heard(page + "Paste code here if prompted > Login successful.\n")
        l.ended(status: 0, auth: ClaudeAuth.Status(loggedIn: true, email: "me@example.com", orgName: "Org"), cancelled: false)
        #expect(l.phase == .done("me@example.com (Org)"))
    }

    @Test func stoppingItGoesBackToNothing() {
        var l = ClaudeLogin()
        l.started()
        l.heard(page + "Paste code here if prompted > ")
        l.ended(status: 15, auth: nil, cancelled: true)
        #expect(l.phase == .idle)
        l.started()
        l.ended(status: 3, auth: nil, cancelled: false)
        #expect(l.phase == .failed("claude auth login stopped with code 3."))
    }

    @Test func checkingSaysWhetherTheLoginStillWorks() {
        let now = Date(timeIntervalSince1970: 1_797_100_000)
        var l = ClaudeLogin()
        l.checking()
        l.checked(ClaudeAuth.Status(loggedIn: true, email: "a@b.dk", loginExpiresAt: "2026-12-11T23:35:03.528Z"), now: now)
        #expect(l.phase == .signedOut, "it ran out")
        l.checking()
        l.checked(ClaudeAuth.Status(loggedIn: true, email: "a@b.dk"), now: now)
        #expect(l.phase == .signedIn("a@b.dk"))
        l.checking()
        l.checked(nil, now: now)
        #expect(l.phase == .failed("Couldn't ask Claude Code whether it is signed in."))
        l.started()
        l.checking()
        #expect(l.phase == .starting, "a check doesn't interrupt a sign-in")
        #expect(ClaudeLogin.Phase.waitingForCode.name == "waitingForCode")
    }

    static func browserPage(port: Int = 57330, state: String = "st4te") -> String {
        "https://claude.com/cai/oauth/authorize?code=true&client_id=client&response_type=code&redirect_uri=http%3A%2F%2Flocalhost%3A\(port)%2Fcallback&scope=user%3Ainference&code_challenge=ch4llenge&code_challenge_method=S256&state=\(state)\n"
    }

    @Test func readsThePageItHandsTheBrowser() {
        let b = ClaudeAuth.browserSignIn(Self.browserPage())
        #expect(b?.port == 57330)
        #expect(b?.state == "st4te")
        #expect(b?.url.absoluteString.hasPrefix("https://claude.com/cai/oauth/authorize?code=true") == true)
        #expect(ClaudeAuth.browserSignIn("https://claude.ai/oauth/authorize?abc") == nil, "the page that shows a code")
        #expect(ClaudeAuth.browserSignIn(Self.browserPage().replacingOccurrences(of: "https://", with: "http://")) == nil)
        #expect(ClaudeAuth.browserSignIn(Self.browserPage().replacingOccurrences(of: "localhost", with: "example.com")) == nil)
        #expect(ClaudeAuth.browserSignIn(Self.browserPage().replacingOccurrences(of: "&state=st4te", with: "")) == nil)
    }

    @Test func handsOnOnlyThisSignInsAnswer() {
        #expect(ClaudeAuth.callbackQuery("code=abc-123&state=st4te", state: "st4te") == "code=abc-123&state=st4te")
        #expect(ClaudeAuth.callbackQuery("state=st4te&code=abc&utm=x", state: "st4te") == "code=abc&state=st4te", "nothing else goes on")
        #expect(ClaudeAuth.callbackQuery("http://localhost:57330/callback?code=abc&state=st4te", state: "st4te") == "code=abc&state=st4te")
        #expect(ClaudeAuth.callbackQuery("error=access_denied&error_description=No%20thanks&state=st4te", state: "st4te")
                == "state=st4te&error=access_denied&error_description=No%20thanks")
        #expect(ClaudeAuth.callbackQuery("code=abc&state=other", state: "st4te") == nil)
        #expect(ClaudeAuth.callbackQuery("code=abc", state: "st4te") == nil)
        #expect(ClaudeAuth.callbackQuery("code=&state=st4te", state: "st4te") == nil)
        #expect(ClaudeAuth.callbackQuery("code=abc&state=", state: "") == nil)
        #expect(ClaudeAuth.callbackQuery("", state: "st4te") == nil)
    }

    @Test func theBrowserHelperWritesThePageDownAndOpensItOnlyWhenAsked() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kb-browser-\(UUID().uuidString)/it's here")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let page = folder.appendingPathComponent("page.txt")
        let quiet = ClaudeAuth.browserScript(writingTo: page.path, open: false)
        #expect(!quiet.contains("open"))
        #expect(ClaudeAuth.browserScript(writingTo: page.path, open: true).hasSuffix("exec /usr/bin/open \"$1\"\n"))
        #if !os(Windows)
        let script = folder.appendingPathComponent("browser.sh")
        try quiet.write(to: script, atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = [script.path, Self.browserPage().trimmingCharacters(in: .newlines)]
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        let written = try String(contentsOf: page, encoding: .utf8)
        #expect(ClaudeAuth.browserSignIn(written)?.state == "st4te")
        #endif
    }

    @Test func waitsForTheBrowserPageAndFinishesWithItsAnswer() {
        var l = ClaudeLogin()
        l.started(expectsBrowser: true)
        let early = l.heard(page + "Paste code here if prompted > ")
        #expect(!early, "the browser page is on its way")
        #expect(l.phase == .starting)
        let tooSoon = l.callback("code=abc&state=st4te")
        #expect(tooSoon == nil, "no browser page yet")
        let heard = l.heardBrowser(Self.browserPage())
        let again = l.heardBrowser(Self.browserPage(port: 1))
        #expect(heard && !again)
        #expect(l.phase == .waitingForCode)
        #expect(l.browser?.port == 57330)
        let wrong = l.callback("code=abc&state=wrong")
        #expect(wrong == nil)
        #expect(l.phase == .waitingForCode)
        let query = l.callback("code=abc&state=st4te")
        #expect(query == "code=abc&state=st4te")
        #expect(l.phase == .finishing)
        let twice = l.callback("code=abc&state=st4te")
        #expect(twice == nil, "one answer per sign-in")
        l.callbackFailed()
        #expect(l.phase == .waitingForCode, "the code still works")
        _ = l.callback("code=abc&state=st4te")
        l.heard("Login successful.\n")
        l.ended(status: 0, auth: ClaudeAuth.Status(loggedIn: true, email: "me@example.com"), cancelled: false)
        #expect(l.phase == .done("me@example.com"))
        l.reset()
        #expect(l.browser == nil)
    }

    @Test func goesOnWithTheCodePageWhenTheBrowserPageDoesntCome() {
        var l = ClaudeLogin()
        l.started(expectsBrowser: true)
        l.heard(page + "Paste code here if prompted > ")
        #expect(l.asksForCode)
        let missing = l.browserMissing()
        #expect(missing)
        #expect(l.phase == .waitingForCode)
        let missingAgain = l.browserMissing()
        let late = l.heardBrowser(Self.browserPage())
        #expect(!missingAgain)
        #expect(late, "a late page still counts")
        var plain = ClaudeLogin()
        plain.started()
        let plainMissing = plain.browserMissing()
        #expect(!plainMissing)
    }

    @Test func factoryCardsSayTheyWaitForTheSignIn() {
        let s = FactoryCardState.Session(busy: false, signInNeeded: true, running: false)
        let state = FactoryCardState.of(active: true, lane: .working, session: s, paused: false)
        #expect(state.kind == .needsYou)
        #expect(state.text == "Waits for you to sign in to Claude again")
    }
}

import AppKit
import KBCore
import KBEngine
import Observation
import SwiftUI

/// Signing Claude Code in again from the app, when sessions fail because its login ran out or was refused. The
/// engine's `ClaudeSignInCenter` holds it for all of MindWheel (the phones show the same and can sign in too); this
/// is the Mac's view of it. Sign In opens the browser on the page that ends on `claude auth login`'s own listener, so
/// signing in there finishes it with nothing to paste, and the failed sessions carry on.
@MainActor
@Observable
final class ClaudeSignIn {
    enum Phase: Equatable {
        /// Asking `claude auth status` whether Claude Code is signed in.
        case checking
        case signedIn(String)
        case signedOut
        /// `claude auth login` runs: in the browser, or waiting for the code from the sign-in page.
        case waiting
        case done(String)
        case failed(String)
    }

    var showSheet = false
    /// The engine's sign-in, once the app wired it.
    @ObservationIgnored var center: ClaudeSignInCenter?
    /// The banner was put away for the problem that started then.
    private var dismissedSince: Date?
    private var everChecked = false

    /// Why sign-in is needed, from the last failure; nil while nothing fails for it.
    var problem: String? { center?.problem?.reason }

    var showsBanner: Bool {
        guard let p = center?.problem else { return false }
        return p.since != dismissedSince
    }

    var headline: String { ClaudeAuth.headline(for: problem) }

    func dismissBanner() { dismissedSince = center?.problem?.since }

    var phase: Phase {
        guard let c = center else { return .checking }
        switch c.login.phase {
        case .idle: return everChecked || c.isNeeded ? .signedOut : .checking
        case .checking: return .checking
        case .signedIn(let a): return .signedIn(a)
        case .signedOut: return .signedOut
        case .starting, .waitingForCode, .finishing: return .waiting
        case .done(let a): return .done(a)
        case .failed(let why): return .failed(why)
        }
    }

    /// The page that ends on a code, for signing in on another device.
    var url: URL? { center?.login.url }
    /// The page `claude auth login` handed the browser: signing in there on this Mac needs no code.
    var browserURL: URL? { center?.login.browser?.url }
    var isWaiting: Bool { phase == .waiting }
    var isChecking: Bool { center?.login.phase == .finishing }
    var startedOnPhone: Bool { center?.startedFrom == "phone" && isWaiting }

    func cancel() { center?.cancel() }

    func check() {
        everChecked = true
        Task { await center?.check() }
    }
}

extension AppModel {
    func wireClaudeSignIn() {
        claudeSignIn.center = engine.claudeSignIn
    }

    func openClaudeSignIn() {
        claudeSignIn.showSheet = true
        if !claudeSignIn.isWaiting { checkClaudeSignIn() }
    }

    func checkClaudeSignIn() {
        guard case .found = claudeAvailability else { return }
        claudeSignIn.check()
    }

    func startClaudeLogin() {
        guard case .found = claudeAvailability else {
            errorMessage = claudeMissingExplanation
            return
        }
        engine.claudeSignIn.dismissResult()
        engine.claudeSignIn.start(openBrowser: true, from: engine.platform.machineWord)
    }

    /// Opens Terminal on `claude auth login`, for when signing in from the app doesn't work.
    func claudeLoginInTerminal() {
        guard case .found(let exe) = claudeAvailability else {
            errorMessage = claudeMissingExplanation
            return
        }
        claudeSignIn.cancel()
        func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let script = """
        #!/bin/zsh -il
        clear
        echo "Sign in to Claude for MindWheel. When it says Login successful, go back to MindWheel and press Check Again."
        echo
        \(quote(exe.path)) auth login
        """
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("KB")
        let url = dir.appendingPathComponent("claude-login.command")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        } catch {
            errorMessage = "Could not write \(url.path): \(error.localizedDescription)"
            return
        }
        NSWorkspace.shared.open(url)
    }
}

/// Across the top of the window while Claude sessions fail to sign in.
struct ClaudeSignInBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let signIn = model.claudeSignIn
        if signIn.showsBanner, let problem = signIn.problem {
            AdaptiveCardLayout(spacing: 10, stackedSpacing: 8, minInfoWidth: 200) {
                Image(systemName: "person.crop.circle.badge.exclamationmark").foregroundStyle(.orange).font(.title3)
                VStack(alignment: .leading, spacing: 1) {
                    Text(signIn.headline).fontWeight(.semibold)
                    Text(ClaudeSignInText.waiting(model.engine.sessions.waitingForSignIn.map(\.title), reason: problem))
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) {
                    Button("Not Now") { signIn.dismissBanner() }
                    Button(signIn.isWaiting ? "Show Sign-In…" : "Sign In…") { model.openClaudeSignIn() }
                        .buttonStyle(.borderedProminent)
                }
                .fixedSize()
            }
            .font(.callout)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.orange.opacity(0.12))
            .overlay(alignment: .bottom) { Divider() }
        }
    }
}

enum ClaudeSignInText {
    /// "2 sessions wait for it: Fix the login, Add tests." or the reason when none does.
    static func waiting(_ titles: [String], reason: String) -> String {
        guard !titles.isEmpty else { return reason }
        let shown = titles.prefix(3).joined(separator: ", ") + (titles.count > 3 ? " and \(titles.count - 3) more" : "")
        return "\(titles.count == 1 ? "1 session waits" : "\(titles.count) sessions wait") for it and carr\(titles.count == 1 ? "ies" : "y") on once you have: \(shown)."
    }
}

/// Signs Claude Code in through the browser, the way `/login` does in the terminal, or with the code the sign-in page
/// shows when signing in on another device.
struct ClaudeSignInSheet: View {
    @Environment(AppModel.self) private var model
    @State private var code = ""

    var body: some View {
        let signIn = model.claudeSignIn
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "person.badge.key.fill").font(.title2).foregroundStyle(Color.accentColor)
                Text("Sign in to Claude").font(.title2.weight(.semibold))
            }
            if let problem = signIn.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content(signIn)
            Divider()
            HStack(spacing: 10) {
                if signIn.phase != .checking, !isDone(signIn.phase) {
                    Button("Use Terminal Instead") { model.claudeLoginInTerminal() }
                        .help("Runs claude auth login in Terminal. Come back and press Check Again when it's done.")
                    Button("Check Again") { model.checkClaudeSignIn() }
                        .disabled(signIn.isWaiting)
                }
                Spacer()
                Button(isDone(signIn.phase) ? "Done" : signIn.isWaiting ? "Stop Signing In" : "Close") {
                    if signIn.isWaiting { signIn.cancel() }
                    signIn.showSheet = false
                }
                .keyboardShortcut(isDone(signIn.phase) ? .defaultAction : .cancelAction)
            }
        }
        .padding(22)
        .frame(minWidth: 340, idealWidth: 480, maxWidth: 520)
        .onChange(of: signIn.isWaiting) { _, waiting in if !waiting { code = "" } }
    }

    private func isDone(_ phase: ClaudeSignIn.Phase) -> Bool {
        if case .done = phase { return true }
        return false
    }

    @ViewBuilder
    private func content(_ signIn: ClaudeSignIn) -> some View {
        switch signIn.phase {
        case .checking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Checking Claude's sign-in…").foregroundStyle(.secondary)
            }
        case .signedIn(let account):
            Text("Claude Code is signed in\(account.isEmpty ? "" : " as \(account)").")
                .fixedSize(horizontal: false, vertical: true)
            Button("Sign In Again in the Browser") { model.startClaudeLogin() }
            Text("If sessions fail again with a Cloudflare page, the network is being blocked: try without the VPN, or another connection.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .signedOut:
            Text("Claude Code isn't signed in. Your browser opens on the Claude sign-in page; sign in there and MindWheel carries on by itself.")
                .fixedSize(horizontal: false, vertical: true)
            Button("Sign In in the Browser") { model.startClaudeLogin() }
                .buttonStyle(.borderedProminent)
        case .waiting:
            waiting(signIn)
        case .done(let account):
            Label("Signed in\(account.isEmpty ? "" : " as \(account)"). The sessions that failed carry on.",
                  systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .fixedSize(horizontal: false, vertical: true)
        case .failed(let message):
            Label("Signing in didn't finish.", systemImage: "xmark.octagon.fill").foregroundStyle(.red)
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Button("Try Again") { model.startClaudeLogin() }
                .buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder
    private func waiting(_ signIn: ClaudeSignIn) -> some View {
        if signIn.isChecking {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Finishing the sign-in…").foregroundStyle(.secondary)
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                ProgressView().controlSize(.small)
                Text(waitingText(signIn))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let browserURL = signIn.browserURL {
                Button("Open the Sign-In Page") { NSWorkspace.shared.open(browserURL) }
                    .font(.callout)
                if let url = signIn.url {
                    DisclosureGroup("Sign in on another device") { codeField(url, intro: "Open this link on the other device, sign in, and paste the code the page shows.") }
                        .font(.callout)
                }
            } else if let url = signIn.url {
                Button("Open the Sign-In Page") { NSWorkspace.shared.open(url) }
                    .font(.callout)
                codeField(url, intro: "The page shows a code once you have signed in: paste it here. Signing in on another device works the same way.")
            }
        }
    }

    private func waitingText(_ signIn: ClaudeSignIn) -> String {
        if signIn.startedOnPhone {
            return signIn.browserURL == nil
                ? "Signing in from your phone. You can finish it here too: sign in on the page and paste the code it shows."
                : "Signing in from your phone. You can finish it here too: open the sign-in page and sign in."
        }
        return "Finish signing in in your browser. MindWheel carries on by itself when you're done."
    }

    private func codeField(_ url: URL, intro: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(intro)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            CopyButton(label: "Copy Link", text: url.absoluteString)
            AdaptiveCardLayout(spacing: 8, stackedSpacing: 6, minInfoWidth: 180) {
                TextField("Code from the sign-in page", text: $code)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(submit)
                    .frame(maxWidth: .infinity)
                Button("Sign In", action: submit)
                    .buttonStyle(.borderedProminent)
                    .disabled(ClaudeAuth.cleanCode(code) == nil)
                    .fixedSize()
            }
        }
        .font(.callout)
        .padding(.top, 4)
    }

    private func submit() {
        guard ClaudeAuth.cleanCode(code) != nil else { return }
        do {
            try model.engine.claudeSignIn.submit(code: code)
        } catch {
            model.errorMessage = (error as? RemoteError)?.message ?? error.localizedDescription
        }
    }
}

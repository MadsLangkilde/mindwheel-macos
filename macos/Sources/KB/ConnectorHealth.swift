import AppKit
import KBCore
import KBEngine

/// What Claude can reach, from `claude mcp list`: checked at launch, when KB comes to the front and after a sync
/// fails, so a connector that was signed out (say, by a password change) shows with what to do, and syncing starts
/// again by itself once it is fixed.
extension AppModel {
    var connectorProblems: [ClaudeConnectors.Problem] { ClaudeConnectors.problems(connectorServers) }

    /// `force` checks now; otherwise at most every 10 minutes, or every 5 seconds while something is broken.
    func checkConnectors(force: Bool = false) {
        guard !connectorsChecking, case .found = claudeAvailability else { return }
        if !force, let at = connectorsChecked {
            let wait: TimeInterval = connectorProblems.isEmpty && !calendarNeedsSignIn ? 600 : 5
            if Date().timeIntervalSince(at) < wait { return }
        }
        connectorsChecking = true
        let hadCalendarProblem = calendarNeedsSignIn
        Task {
            let r = await runClaude(["mcp", "list"])
            connectorsChecking = false
            connectorsChecked = Date()
            guard let r else { return }
            let servers = ClaudeConnectors.parse(r.stdout)
            // Only for a setup finished before MindWheel asked; a new one picks the calendar in its Tools step.
            if r.status == 0, onboardingCompleted { engine.adoptCalendarSource(from: servers) }
            guard !servers.isEmpty else { return }
            connectorServers = servers
            if let s = calendarSource.server(in: servers) {
                calendarStatus = s.status == .connected ? "connected" : s.status == .needsAuth ? "needs-auth"
                    : s.status == .failed ? "failed" : calendarStatus
            }
            if hadCalendarProblem, !calendarNeedsSignIn {
                notice = "\(calendarSource.title) is connected again. Syncing the calendar."
                syncCalendar()
            }
            scheduleConnectorRecheck()
        }
    }

    /// While something is broken, checks again by itself: every 10 seconds for five minutes after Reconnect (the
    /// fix usually happens in the browser meanwhile), else every 30 seconds while KB is in front. Stops once all works.
    func scheduleConnectorRecheck() {
        connectorTimer?.invalidate()
        connectorTimer = nil
        guard !connectorProblems.isEmpty || calendarNeedsSignIn else {
            connectorFixStarted = nil
            return
        }
        let eager = connectorFixStarted.map { Date().timeIntervalSince($0) < 300 } ?? false
        connectorTimer = Timer.scheduledTimer(withTimeInterval: eager ? 10 : 30, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if eager || NSApp.isActive { self.checkConnectors(force: true) } else { self.scheduleConnectorRecheck() }
            }
        }
    }

    /// The fix for a connector: a browser sign-in for one that was signed out, claude.ai's Connectors page for one
    /// Claude doesn't list, and another check for one that fails (an outage: signing in doesn't help).
    func fixConnector(_ problem: ClaudeConnectors.Problem?) {
        connectorFixStarted = Date()
        scheduleConnectorRecheck()
        guard let problem else {
            NSWorkspace.shared.open(ConnectionsSettingsView.connectorsURL)
            return
        }
        switch problem.fix {
        case .connectorsPage: NSWorkspace.shared.open(ConnectionsSettingsView.connectorsURL)
        case .checkAgain: checkConnectors(force: true)
        case .signIn: signIn(problem.server)
        }
    }

    /// `claude mcp login` in a pseudo-terminal: the browser opens on the tool's sign-in page, and the command ends
    /// once the browser has answered. No Terminal window. After ten minutes it gives up.
    func signIn(_ server: ClaudeConnectors.Server) {
        guard case .found(let exe) = claudeAvailability else {
            errorMessage = claudeMissingExplanation
            return
        }
        cancelConnectorSignIn()
        let command = ClaudeConnectors.signInCommand(claude: exe.path, server: server)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: command.executable)
        p.arguments = command.arguments
        p.environment = claudeEnvironment()
        p.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        let name = server.displayName
        p.terminationHandler = { proc in
            let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let status = proc.terminationStatus
            let killed = proc.terminationReason == .uncaughtSignal
            Task { @MainActor [weak self] in
                guard let self, self.connectorSignIn === proc else { return }
                self.connectorSignIn = nil
                self.connectorSigningIn = nil
                if killed { return }
                switch ClaudeConnectors.signInOutcome(status: status, output: text) {
                case .signedIn:
                    self.notice = "\(name) is signed in again."
                case .unsupported:
                    if server.fromClaudeAI {
                        NSWorkspace.shared.open(ConnectionsSettingsView.connectorsURL)
                    } else {
                        self.signInToConnectors(server.name)
                    }
                case .failed(let why):
                    self.notice = "Signing in to \(name) didn't finish: \(why)"
                }
                self.checkConnectors(force: true)
            }
        }
        do {
            try p.run()
        } catch {
            notice = "Couldn't start the sign-in: \(error.localizedDescription)"
            return
        }
        connectorSignIn = p
        connectorSigningIn = name
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(600))
            guard let self, self.connectorSignIn === p, p.isRunning else { return }
            self.cancelConnectorSignIn()
            self.notice = "The sign-in to \(name) wasn't finished in the browser. Press Sign In to try again."
        }
    }

    func cancelConnectorSignIn() {
        guard let p = connectorSignIn else { return }
        connectorSignIn = nil
        connectorSigningIn = nil
        if p.isRunning { p.terminate() }
    }

    /// A Claude session that finds out why the tools KB uses don't work and walks the user through fixing them.
    func troubleshootConnections() {
        let lines = connectorServers.map { "- \($0.name): \($0.status.rawValue)" }.joined(separator: "\n")
        let failures = [calendarSync.error.map { "Last calendar sync: \($0)" }, emailSync.error.map { "Last email scan: \($0)" }]
            .compactMap { $0 }.joined(separator: "\n")
        let brief = """
        Help me find out why KB can't reach my tools, and fix it with me. KB reaches my calendar, mail, chat, Jira and the rest through Claude's connectors.\(calendarSource.isSet ? " My calendar is \(calendarSource.title), through the `\(calendarSource.server)` connector." : "")

        `claude mcp list` said:
        \(lines.isEmpty ? "(not checked yet)" : lines)
        \(failures.isEmpty ? "" : "\n\(failures)\n")
        1. Run `claude mcp list` yourself to see it now, and for each tool KB needs, try one small read with it (for the calendar: today's events, one only).
        2. Explain each failure in a line, in plain words: "needs authentication" is an expired or revoked sign-in, often after a password change; claude.ai connectors are reconnected at claude.ai → Settings → Connectors (https://claude.ai/settings/connectors), others in Claude Code's `/mcp`.
        3. Tell me exactly what to click, one tool at a time, and wait for me to say it's done before checking again.
        4. When everything works, run `kb sync calendar` and tell me what it said.
        Never ask me for a password or a token in this chat.
        """
        mode = .plan
        sidebarSelection = .sessions
        newSession(title: "Fix my connections", message: brief, display: "Troubleshoot my connections with \(Brain.name)", space: .plan)
    }
}

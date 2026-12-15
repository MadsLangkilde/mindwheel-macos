import Foundation
import Testing
@testable import KBCore

@Suite struct ConnectorProblemTests {
    @Test func signedOutClaudeAIConnectorIsAProblemWithItsFix() {
        let servers = ClaudeConnectors.parse("""
        claude.ai Microsoft Learn: https://learn.microsoft.com/api/mcp - ✔ Connected
        claude.ai Microsoft 365: https://microsoft365.mcp.claude.com/mcp - ! Needs authentication
        claude.ai Slack: https://mcp.slack.com/mcp - ✔ Connected
        """)
        let problems = ClaudeConnectors.problems(servers)
        #expect(problems.map(\.service.id) == ["m365"])
        #expect(problems.first?.headline == "Microsoft 365 needs signing in")
        #expect(problems.first?.advice.contains("password change") == true)
        #expect(problems.first?.fix == .signIn && problems.first?.fixTitle == "Sign In…")
    }

    @Test func oneWorkingServerIsEnoughAndUnusedToolsArentProblems() {
        let servers = [ClaudeConnectors.Server(name: "jira-old", target: "x", status: .failed),
                       ClaudeConnectors.Server(name: "claude.ai Atlassian", target: "y", status: .connected)]
        #expect(ClaudeConnectors.problems(servers).isEmpty)
        #expect(ClaudeConnectors.problems([]).isEmpty)
        let local = ClaudeConnectors.problems([.init(name: "slack", target: "npx slack", status: .failed)])
        #expect(local.first?.headline == "Slack isn't working")
        #expect(local.first?.fix == .checkAgain && local.first?.fixTitle == "Try Again")
    }

    @Test func signingInRunsMcpLoginInAPseudoTerminal() {
        let figma = ClaudeConnectors.Server(name: "figma", target: "https://mcp.figma.com/mcp", status: .needsAuth)
        let c = ClaudeConnectors.signInCommand(claude: "/bin/claude", server: figma)
        #expect(c.executable == "/usr/bin/script" && c.arguments == ["-q", "/dev/null", "/bin/claude", "mcp", "login", "figma"])
    }

    @Test func aSignInOutcomeReadsTheTerminalOutput() {
        #expect(ClaudeConnectors.signInOutcome(status: 0, output: "Starting authentication for \"figma\"…\r\nAuthenticated.\r\n") == .signedIn)
        #expect(ClaudeConnectors.signInOutcome(status: 1, output: "error: unknown command 'login'\n") == .unsupported)
        let failed = "^D\u{1B}[2KStarting authentication for \"figma\"…\r\n\u{1B}[31mSDK auth failed: Dynamic Client Registration rejected (HTTP 503)\u{1B}[0m\r\n"
        #expect(ClaudeConnectors.signInOutcome(status: 1, output: failed) == .failed("SDK auth failed: Dynamic Client Registration rejected (HTTP 503)"))
    }
}

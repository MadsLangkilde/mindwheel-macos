import Testing
@testable import KBCore

@Suite struct PendingDenialsTests {
    let comment = "Bash(gh pr comment 12 --body hi)"

    @Test func aReplyWithoutTheCallKeepsTheRefusal() {
        // The user answered a question; Claude only wrote back.
        #expect(PendingDenials.after(pending: [comment], refused: [], ran: []) == [comment])
        #expect(PendingDenials.after(pending: [comment], refused: [], ran: ["Read", "Bash(gh pr view 12)"]) == [comment])
    }

    @Test func theSameCallRunningSettlesIt() {
        #expect(PendingDenials.after(pending: [comment], refused: [], ran: ["Bash(gh pr comment 12 --body other)"]).isEmpty)
        #expect(PendingDenials.after(pending: ["WebFetch(https://x)"], refused: [], ran: ["WebFetch"]).isEmpty)
        #expect(PendingDenials.after(pending: ["mcp__ado__post"], refused: [], ran: ["mcp__ado__post"]).isEmpty)
    }

    @Test func refusedAgainShowsOnce() {
        #expect(PendingDenials.after(pending: [comment], refused: [comment], ran: ["Bash(gh pr comment 12 --body hi)"]) == [comment])
        #expect(PendingDenials.after(pending: [comment], refused: ["Write(x.md)"], ran: []) == [comment, "Write(x.md)"])
    }

    @Test func allowPatterns() {
        #expect(PendingDenials.allowPattern(comment) == "Bash(gh:*)")
        #expect(PendingDenials.allowPattern("Write(x.md)") == "Write")
        #expect(PendingDenials.allowPattern("mcp__ado__post") == "mcp__ado__post")
    }
}

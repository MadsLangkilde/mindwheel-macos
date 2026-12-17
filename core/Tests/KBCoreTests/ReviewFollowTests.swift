import Foundation
import Testing
@testable import KBCore

struct ReviewFollowTests {
    @Test func whatTheAuthorDidIsToldAndNothingElse() {
        let was = ReviewedPR.Info(url: "u", head: "a", replied: "2026-01-01T10:00:00Z", threads: "7:active,8:active")
        #expect(was.changes(since: was) == nil)
        var now = was
        now.head = "b"
        #expect(now.changes(since: was) == "new commits were pushed")
        now = was
        now.replied = "2026-01-02T10:00:00Z"
        now.threads = "7:fixed,8:closed"
        #expect(now.changes(since: was) == "someone else commented, 2 comment threads were resolved")
        // A thread the reviewer opened again, or a new one of theirs, isn't the author's doing.
        now = was
        now.threads = "7:active,8:active,9:active"
        #expect(now.changes(since: was) == nil)
    }

    @Test func infoIsReadFromKbPrState() throws {
        let json = #"{"prs":[{"id":5,"status":"active","title":"T","url":"https://x/5","head":"abc","replied":"r","threads":"7:fixed"},{"id":6,"status":"unknown","title":""}]}"#
        let info = try ReviewedPR.decodeInfo(json)
        #expect(info[5] == ReviewedPR.Info(url: "https://x/5", head: "abc", replied: "r", threads: "7:fixed"))
        #expect(info[6] == ReviewedPR.Info())
        #expect(ReviewedPR.lookAgain(5, changes: "new commits were pushed").hasPrefix("!5 changed since you last looked: new commits were pushed."))
    }
}

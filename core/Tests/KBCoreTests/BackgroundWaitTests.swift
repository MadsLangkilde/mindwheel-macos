import Foundation
import Testing
@testable import KBCore

@Suite struct BackgroundWaitTests {
    @Test func repliesThatWaitForARunAreFound() {
        #expect(BackgroundWait.waitsForRun("I started the full test suite. Waiting for the test suite to finish."))
        #expect(BackgroundWait.waitsForRun("The build is running in the background; I'll report back once it finishes."))
        #expect(BackgroundWait.waitsForRun("Fixed the parser.\n\nNow waiting on `./gradlew test` to complete."))
        #expect(BackgroundWait.waitsForRun("Tests are still running. I'll check back when they are done."))
    }

    @Test func otherRepliesAreNot() {
        #expect(!BackgroundWait.waitsForRun("All 212 tests pass and the build is green."))
        #expect(!BackgroundWait.waitsForRun("Should I wait for the test suite to finish?"), "a question waits on the user")
        #expect(!BackgroundWait.waitsForRun("**Run the tests now?**\n\n```choices\nYes (Recommended)\nNo\n```"))
        #expect(!BackgroundWait.waitsForRun("While waiting for the build to finish I read the logs.\n\nEverything passes now."),
                "only the last paragraph counts")
        #expect(!BackgroundWait.waitsForRun("I'm waiting for your answer on the colours."), "nothing runs")
        #expect(!BackgroundWait.waitsForRun(""))
    }

    @Test func theAnswerForAReplyIsRemembered() {
        let waits = "Started `swift test` (\(UUID().uuidString)). Waiting for the tests to finish."
        let done = "All tests pass (\(UUID().uuidString))."
        #expect(BackgroundWait.waitsForRun(waits) && !BackgroundWait.waitsForRun(done))
        #expect(BackgroundWait.asked.value(waits) == true && BackgroundWait.asked.value(done) == false)
        #expect(BackgroundWait.waitsForRun(waits) && !BackgroundWait.waitsForRun(done))
    }

    @Test func nudgesComeLaterEachTimeAndStopAtTheCap() {
        let reply = "Waiting for the tests to finish."
        let at = Date(timeIntervalSince1970: 1_000_000)
        func nudge(after s: TimeInterval, nudges: Int = 0, busy: Bool = false, needsUser: Bool = false, tasks: Int = 0) -> Bool {
            BackgroundWait.shouldNudge(reply: reply, repliedAt: at, now: at.addingTimeInterval(s), busy: busy,
                                       needsUser: needsUser, backgroundTasks: tasks, nudges: nudges)
        }
        #expect(!nudge(after: 30))
        #expect(nudge(after: 61))
        #expect(!nudge(after: 61, nudges: 1) && nudge(after: 121, nudges: 1))
        #expect(nudge(after: 241, nudges: 2))
        #expect(!nudge(after: 10_000, nudges: BackgroundWait.maxNudges))
        #expect(!nudge(after: 61, busy: true))
        #expect(!nudge(after: 61, needsUser: true))
        #expect(!nudge(after: 61, tasks: 1), "Claude Code wakes it when its own background task ends")
    }

    @Test func backgroundTaskLinesAreCounted() {
        let started = #"{"type":"system","subtype":"background_tasks_changed","tasks":[{"task_id":"b1","task_type":"local_bash"}]}"#
        let ended = #"{"type":"system","subtype":"background_tasks_changed","tasks":[]}"#
        #expect(ClaudeStreamLine.parse(started) == [.backgroundTasks(1)])
        #expect(ClaudeStreamLine.parse(ended) == [.backgroundTasks(0)])
    }

    @Test func sessionsAreToldToRunTestsInTheForeground() {
        #expect(ClaudeModes.session(project: nil, projectTitle: nil, kbRoot: "/kb").contains(ClaudeModes.foregroundRule))
    }
}

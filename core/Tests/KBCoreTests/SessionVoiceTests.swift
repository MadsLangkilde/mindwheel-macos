import Testing
@testable import KBCore

struct SessionVoiceTests {
    typealias Item = SessionVoiceFollower.Item

    @Test func progressAsMessagesFinishThenTheAnswer() {
        var f = SessionVoiceFollower()
        var items = [Item(role: "user", text: "earlier"), Item(role: "assistant", text: "earlier answer")]
        f.begin(count: items.count)
        items.append(Item(role: "user", text: "find the bug"))
        f.markSent()
        #expect(f.update(items: items, busy: true).isEmpty)

        items.append(Item(role: "assistant", text: "Looking at the login flow"))
        #expect(f.update(items: items, busy: true).isEmpty, "it may still be streaming")
        items.append(Item(role: "tool", text: "Read Login.kt"))
        #expect(f.update(items: items, busy: true) == [.progress("Looking at the login flow")])

        items.append(Item(role: "assistant", text: "Found it: the token expires too early."))
        #expect(f.update(items: items, busy: false) == [.answer("Found it: the token expires too early.")])
        #expect(!f.following)
        #expect(f.update(items: items + [Item(role: "assistant", text: "late")], busy: false).isEmpty)
    }

    @Test func aSessionThatFinishesWithoutWordsIsDoneQuietly() {
        var f = SessionVoiceFollower()
        f.begin(count: 0)
        f.markSent()
        #expect(f.update(items: [Item(role: "user", text: "archive it"), Item(role: "tool", text: "kb …")], busy: false) == [.doneQuietly])
    }

    @Test func notBusyBeforeTheMessageWentIsNotTheEnd() {
        var f = SessionVoiceFollower()
        f.begin(count: 0)
        #expect(f.update(items: [], busy: false).isEmpty)
        #expect(f.following)
    }

    @Test func promptsAndTools() {
        #expect(SessionVoice.prompt(.progress("x")) == "[Progress] x")
        #expect(SessionVoice.prompt(.answer("y")) == "[Answer] y")
        #expect(SessionVoice.tools.compactMap { $0["name"]?.string } == [SessionVoice.work, SessionVoice.stop])
        #expect(SessionVoice.instructions(session: "Login bug", project: "Web").contains("\"Login bug\" in the project Web"))
        #expect(SessionVoice.canonical("send_to_session") == SessionVoice.work)
        #expect(SessionVoice.canonical("stop_session") == SessionVoice.stop)
        #expect(SessionVoice.canonical(SessionVoice.work) == SessionVoice.work)
    }

    /// Nothing the voice model is given invites it to sound like a go-between.
    @Test func itTalksAsTheOneDoingTheWork() {
        let text = SessionVoice.instructions(session: "Backlog", project: nil, status: SessionVoice.status(.init(working: false)))
        #expect(text.contains("first person"))
        #expect(text.contains("Preparing is not starting"))
        let given = SessionVoice.tools.map(\.jsonString).joined() + SessionVoice.queuedResult(workingOn: "x") + SessionVoice.stoppedResult
            + SessionVoice.idleResult + SessionVoice.goneResult + SessionVoice.emptyResult
            + (0..<SessionVoice.onIt.count).map { SessionVoice.startedResult(turn: $0) }.joined()
        for phrase in ["session", "pass it on", "passed on", "hand it", "handed", "the assistant", "someone"] {
            #expect(!given.lowercased().contains(phrase), "\(phrase)")
        }
        let names = SessionVoice.tools.compactMap { $0["name"]?.string }.joined()
        #expect(!names.contains("session"))
    }

    @Test func itSaysItsOnItADifferentWayEachTime() {
        let said = (0..<SessionVoice.onIt.count).map { SessionVoice.startedResult(turn: $0) }
        #expect(Set(said).count == SessionVoice.onIt.count)
        #expect(SessionVoice.startedResult(turn: SessionVoice.onIt.count) == said[0])
        #expect(said.allSatisfy { $0.contains("Don't guess at the result") })
    }

    @Test func voiceStartedAgainKnowsWhereThingsStand() {
        let busy = SessionVoice.status(.init(working: true, request: "Fix the   login bug", activity: "Step 2 of 4: Writing the test",
                                             queued: 2, question: nil))
        #expect(busy.contains("You're working on “Fix the login bug”."))
        #expect(busy.contains("Right now: Step 2 of 4: Writing the test."))
        #expect(busy.contains("2 more requests wait"))
        let idle = SessionVoice.status(.init(working: false, question: "Which branch?"))
        #expect(idle.contains("You're not working on anything right now."))
        #expect(idle.contains("“Which branch?”"))
        let text = SessionVoice.instructions(session: "S", project: nil, status: idle, recap: "R")
        #expect(text.contains(idle) && text.hasSuffix("R"))
        #expect(text.contains("Answer at once yourself, without do_work"))
    }

    @Test func voiceStartedAgainGetsTheConversationSoFarNewestLast() {
        #expect(SessionVoice.recap([]) == nil)
        #expect(SessionVoice.recap([(user: true, text: "   ")]) == nil)
        let r = SessionVoice.recap([(user: true, text: "Add the login bug"), (user: false, text: "Added it to the list.")])!
        #expect(r.hasSuffix("User: Add the login bug\nYou: Added it to the list."))
        #expect(r.contains("not how things are now"))
        #expect(SessionVoice.instructions(session: "S", project: nil, recap: r).hasSuffix(r))

        let long = (0..<40).map { (user: $0 % 2 == 0, text: "turn \($0) " + String(repeating: "word ", count: 60)) }
        let cut = SessionVoice.recap(long, limit: 1_000, turnLimit: 100)!
        #expect(cut.contains("turn 39"))
        #expect(!cut.contains("turn 0 "))
        #expect(cut.count < 1_300)
    }
}

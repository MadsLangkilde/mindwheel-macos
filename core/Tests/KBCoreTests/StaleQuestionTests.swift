import Foundation
import Testing
@testable import KBCore

@Suite struct StaleQuestionTests {
    let asked = Date(timeIntervalSince1970: 1_000)
    func at(_ s: Double) -> Date { asked.addingTimeInterval(s) }

    @Test func aQuestionIsPastOnceTheSessionRepliedAfterHearingFromTheUser() {
        #expect(!StaleQuestion.movedOn(after: asked, [.init(.reply, at: at(5))], sessionsAnswer: false))
        #expect(!StaleQuestion.movedOn(after: asked, [.init(.fromUser, at: at(5))], sessionsAnswer: false))
        #expect(StaleQuestion.movedOn(after: asked, [.init(.fromUser, at: at(5)), .init(.reply, at: at(9))], sessionsAnswer: false))
        #expect(!StaleQuestion.movedOn(after: asked, [.init(.fromUser, at: at(-5)), .init(.reply, at: at(9))], sessionsAnswer: false))
        #expect(!StaleQuestion.movedOn(after: asked, [.init(.fromApp, at: at(5)), .init(.reply, at: at(9))], sessionsAnswer: true))
    }

    @Test func onlyAMembersLeadAnswersForTheUser() {
        let heard: [StaleQuestion.Message] = [.init(.fromSession, at: at(5)), .init(.reply, at: at(9))]
        #expect(!StaleQuestion.movedOn(after: asked, heard, sessionsAnswer: false))
        #expect(StaleQuestion.movedOn(after: asked, heard, sessionsAnswer: true))
    }

    @Test func whoSentAMessage() {
        #expect(StaleQuestion.kind(userMessage: "Use B", from: nil) == .fromUser)
        #expect(StaleQuestion.kind(userMessage: "B", from: "the user via the factory") == .fromUser)
        #expect(StaleQuestion.kind(userMessage: "B", from: ChatSender.voice) == .fromUser)
        #expect(StaleQuestion.kind(userMessage: "[From Icons (lead)]\nUse B", from: nil) == .fromSession)
        #expect(StaleQuestion.kind(userMessage: "Paused", from: "the factory") == .fromApp)
        #expect(StaleQuestion.kind(userMessage: "Note", from: ChatSender.app) == .fromApp)
    }

    @Test func aFactoryQuestionClosesWhenItsWorkIsOver() {
        #expect(StaleQuestion.factoryReason(taskActive: true, sessionGone: false, movedOn: false) == nil)
        #expect(StaleQuestion.factoryReason(taskActive: false, sessionGone: false, movedOn: false) == "the work finished")
        #expect(StaleQuestion.factoryReason(taskActive: true, sessionGone: true, movedOn: false) != nil)
        #expect(StaleQuestion.factoryReason(taskActive: true, sessionGone: false, movedOn: true) != nil)
    }

    @Test func claudesVerdictAndThePrompt() {
        #expect(StaleQuestion.parse(#"Sure. {"stillOpen": false, "because": "the lead chose B"}"#) == .init(stillOpen: false, because: "the lead chose B"))
        #expect(StaleQuestion.parse("no idea") == nil)
        let p = StaleQuestion.prompt(session: "Icons", question: "A or B?",
                                     later: (1...10).map { .init(who: "Lead", text: "line \($0)\nmore") }, limit: 7, count: 3)
        #expect(p.contains("A or B?") && p.contains("line 10") && !p.contains("line 7"))
        #expect(!p.contains("line 8 more"))
        #expect(StaleQuestion.note("the lead chose B.") == "This question no longer needs you: the lead chose B.")
    }
}

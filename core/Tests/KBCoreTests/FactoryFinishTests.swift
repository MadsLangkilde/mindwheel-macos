import Foundation
import Testing
@testable import KBCore

@Suite struct FactoryFinishTests {
    private func task(active: Bool = true, doneByUser: Bool? = nil) -> FactoryTask {
        var t = FactoryTask(workItem: 7, title: "Login", scope: "app", sessionID: "s1")
        if !active { t.finished = Date() }
        t.doneByUser = doneByUser
        return t
    }

    @Test func movedToDoneByTheUserStaysDone() {
        let open = WorkLanding(state: .pullRequest)
        #expect(FactoryLane.of(task(active: false), occupiesSlot: false, waitsOnUser: false, landing: open) == .review)
        #expect(FactoryLane.of(task(active: false, doneByUser: true), occupiesSlot: false, waitsOnUser: false, landing: open) == .done)
        #expect(FactoryLane.of(task(doneByUser: true), occupiesSlot: true, waitsOnUser: true, landing: open) == .done)
    }

    @Test func onlyCardsWaitingInReviewOrOnTheUserCanBeFinished() {
        #expect(FactoryLane.canFinish(task(), lane: .review, busy: false))
        #expect(FactoryLane.canFinish(task(), lane: .needsYou, busy: false))
        #expect(!FactoryLane.canFinish(task(), lane: .review, busy: true))
        #expect(!FactoryLane.canFinish(task(), lane: .working, busy: false))
        #expect(!FactoryLane.canFinish(task(), lane: .done, busy: false))
        #expect(!FactoryLane.canFinish(task(doneByUser: true), lane: .review, busy: false))
    }

    @Test func aSessionQueuesItsListInTheFactory() {
        let json = #"{"kind":"factory_queue","from":"s1","titles":[" Dark mode ","","Login"],"factory":"f1","type":"bug","start":true}"#
        #expect(CrewOrder.parse(Data(json.utf8)) == .factoryQueue(from: "s1", factory: "f1", titles: ["Dark mode", "Login"], kind: "bug", start: true))
        let plain = #"{"kind":"factory_queue","from":"s1","titles":["A"]}"#
        #expect(CrewOrder.parse(Data(plain.utf8)) == .factoryQueue(from: "s1", factory: nil, titles: ["A"], kind: "pbi", start: false))
        #expect(CrewOrder.parse(Data(#"{"kind":"factory_queue","from":"s1","titles":[]}"#.utf8)) == nil)
        #expect(CrewOrder.parse(Data(#"{"kind":"factory_queue","from":"cli","titles":["A"]}"#.utf8)) == nil)
    }

    @Test func whatTheUserWroteInTheTerminalIsTheirs() {
        let label = ChatSender.outside("Terminal")
        #expect(ChatSender.isTheUser(label))
        let s = ChatSender.of(role: "user", text: "Run the tests", from: label)
        #expect(s == ChatSender(name: "Terminal", kind: .outside, body: "Run the tests"))
        #expect(StaleQuestion.kind(userMessage: "Run the tests", from: label) == .fromUser)
    }
}

import Foundation
import Testing
@testable import KBCore

@Suite struct KnowledgeAskTests {
    @Test func questionsOnlyAboutFilingKnowledgeAreKnowledgeAsks() {
        #expect(KnowledgeAsk.isOnly(reply: """
        I've added that to task five. This replaces the earlier decision that styles are bought in the shop, so should I record the new rule as a decision?

        ```choices
        Yes, record it as a decision (Recommended)
        No, just keep it in the task
        ```
        """))
        #expect(KnowledgeAsk.isOnly(reply: """
        Taking daily and shop out of that menu is a lasting product choice, so I can note it as a decision.

        ```choices
        Record it as a decision (Recommended)
        Don't record it
        ```
        """))
        #expect(KnowledgeAsk.isOnly(reply: """
        **Record these as decisions?**

        ```choices multi
        Every level has a single goal (Recommended)
        A tap on a level on the map selects it; START plays it (Recommended)
        Don't record any
        ```
        """))
        #expect(KnowledgeAsk.isOnly(question: "Should I save this as a fact in MindWheel?", options: ["Yes", "No"]))
        #expect(KnowledgeAsk.isOnly(question: "Add this to the knowledge base?", options: []))
    }

    @Test func otherQuestionsArent() {
        #expect(!KnowledgeAsk.isOnly(reply: "**Merge #156 into `main` and push it?**\n\n```choices\nMerge into main and push (Recommended)\nLeave it for now\n```"))
        #expect(!KnowledgeAsk.isOnly(reply: "**Resolve #138 and archive this session?**\n\n```choices\nResolve #138 and archive this session (Recommended)\nKeep it open\n```"))
        #expect(!KnowledgeAsk.isOnly(reply: "**Close the open follow-up on Color Lab's backdrop?**\n\n```choices\nClose it as resolved by #95 (Recommended)\nLeave it open\n```"))
        #expect(!KnowledgeAsk.isOnly(reply: "**Which collection should the default buttons use?**\n\n```choices\nCollection D (Recommended)\nCollection E\n```"))
        // Filing knowledge and doing other work in one: the other work makes it a question about the task.
        #expect(!KnowledgeAsk.isOnly(question: "Merge it and record the decision?", options: ["Yes", "No"]))
        #expect(!KnowledgeAsk.isOnly(question: "Should I record the decision?", options: ["Record it and open the pull request", "No"]))
        #expect(!KnowledgeAsk.isOnly(question: "Which database should it use?", options: ["Postgres", "SQLite"]))
    }

    @Test func aFactoryQuestionAboutKnowledgeStandsApartFromTheTask() {
        let filed = FactoryQuestion(sessionID: "s", workItem: 7, checkpoint: FactoryQuestion.knowledgeCheckpoint,
                                    text: "Record it?", options: ["Record it as a decision", "Don't record it"])
        #expect(filed.isKnowledgeAsk && filed.standsApart)
        let byText = FactoryQuestion(sessionID: "s", workItem: 7, checkpoint: nil, text: "Should I record this as a decision?", options: ["Yes", "No"])
        #expect(byText.isKnowledgeAsk)
        let gate = FactoryQuestion(sessionID: "s", workItem: 7, checkpoint: "missingKnowledge", text: "Which API version?", options: ["v2", "v1"])
        #expect(!gate.isKnowledgeAsk && !gate.standsApart)
        let newItem = FactoryQuestion(sessionID: "s", workItem: 7, checkpoint: "newWorkItems", text: "Create a work item: X?", options: ["Create it", "Leave it"])
        #expect(!newItem.isKnowledgeAsk && newItem.standsApart)

        #expect(filed.isAnswered(by: "Record it as a decision"))
        #expect(filed.isAnswered(by: "no."))
        #expect(!filed.isAnswered(by: "Carry on with the tests first"))
    }

    @Test func requeueKeepsQuestionsAboutKnowledge() {
        var run = FactoryRun(endsAt: nil)
        run.tasks = [FactoryTask(workItem: 7, title: "x", scope: "a", sessionID: "s")]
        run.questions = [
            FactoryQuestion(sessionID: "s", workItem: 7, checkpoint: nil, text: "Postgres or SQLite?", options: []),
            FactoryQuestion(sessionID: "s", workItem: 7, checkpoint: FactoryQuestion.knowledgeCheckpoint, text: "Record it?", options: []),
        ]
        _ = run.requeue(7, note: nil, keepWork: false)
        #expect(run.questions.map(\.text) == ["Record it?"])
    }

    @Test func theQueueHoldsOnlyItemsTheRunHasntTaken() throws {
        var f = Factory(name: "Line", run: FactoryRun(endsAt: nil))
        f.run?.tasks = [FactoryTask(workItem: 140, title: "Started a moment ago", scope: "a", sessionID: "s")]
        f.queue([140, 141, 141])
        #expect(f.queued == [141])
        // A queue saved before this, with items the run took since, reads back without them.
        f.queued = [126, 140, 141]
        f.run?.tasks.append(FactoryTask(workItem: 126, title: "Done", scope: "a", sessionID: "t"))
        let back = Factory.decodeList(try #require(Factory.encodeList([f])))
        #expect(back.first?.queued == [141])
    }
}

@Suite struct ListsForLaterTests {
    @Test func sessionsTheUserTalksToOnlyCollectAListUntilItIsHandedOver() {
        for p in [ClaudeModes.session(project: "p", projectTitle: "P", kbRoot: "/kb"), ClaudeModes.overseer(kbRoot: "/kb")] {
            #expect(p.contains(ClaudeModes.listsForLater))
        }
        #expect(ClaudeModes.listsForLater.contains("create no work items, queue nothing, start nothing"))
        #expect(ClaudeModes.listsForLater.contains("only what is still open"))
    }
}

@Suite struct KnowledgeAskFollowUpTests {
    @Test func aShortQuestionAfterFactsOnOfferIsAboutTheKnowledgeBase() {
        #expect(KnowledgeAsk.isOnly(reply: """
        #247 is merged into main. Two things worth keeping as facts:

        1. A size worked out from its room is floored at 0.
        2. A picture with no pixels comes out as one clear pixel.

        Add them?
        """))
        #expect(KnowledgeAsk.isOnly(reply: "I'd propose this as a decision for the KB: tests run on the lighter emulator.\n\nShould I record it?"))
        #expect(KnowledgeAsk.isOnly(reply: """
        Worth keeping in the knowledge base: lockHardwareCanvas waits on the RenderThread.

        **Want me to write it down?**

        ```choices
        Add both (Recommended)
        Only the first
        Neither
        ```
        """))
    }

    @Test func aShortQuestionAboutOtherWorkIsNot() {
        #expect(!KnowledgeAsk.isOnly(reply: "I proposed one fact in the inbox. The tests pass.\n\nShould I add a test for the empty case?"))
        #expect(!KnowledgeAsk.isOnly(reply: "I recorded the decision as a fact. Should I start on #12 next?"))
        #expect(!KnowledgeAsk.isOnly(reply: "Two facts are in the inbox.\n\nShould I open the PR?"))
        #expect(!KnowledgeAsk.isOnly(reply: "Everything is done.\n\nAdd them?"))
        #expect(!KnowledgeAsk.isOnly(reply: """
        One fact worth keeping: the emulator is slow while builds run.

        Keep it?

        ```choices
        Keep it and merge into main
        No
        ```
        """))
    }
}

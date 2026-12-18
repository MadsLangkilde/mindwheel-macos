import Testing
@testable import KBCore

@Suite struct OpenQuestionTests {
    @Test func choicesWaitOnTheUser() {
        let reply = "**Record it?**\n\n```choices\nYes (Recommended)\nNo\n```"
        #expect(OpenQuestion.waitsOnUser(reply))
        #expect(OpenQuestion.of(reply) == nil)
    }

    @Test func bareQuestionDoesNotWaitButIsFound() {
        let reply = "So it's probably from the docs. That makes it a good question for your colleague: where does this come from, and what counts as \"repeated\"?"
        #expect(!OpenQuestion.waitsOnUser(reply))
        #expect(OpenQuestion.of(reply) == "That makes it a good question for your colleague: where does this come from, and what counts as \"repeated\"?")
    }

    @Test func statementIsNoQuestion() {
        #expect(OpenQuestion.of("All done. The PR is up.") == nil)
    }

    @Test func asksOncePerReplyAndNeverAboutItsOwnRequest() {
        let reply = "Should I push it?"
        #expect(OpenQuestion.shouldAsk(reply: reply, turnTag: nil, alreadyAsked: false))
        #expect(!OpenQuestion.shouldAsk(reply: reply, turnTag: nil, alreadyAsked: true))
        #expect(!OpenQuestion.shouldAsk(reply: reply, turnTag: "open-question-1", alreadyAsked: false))
        #expect(!OpenQuestion.shouldAsk(reply: reply, turnTag: "connect", alreadyAsked: false))
    }

    @Test func everySessionPromptSaysQuestionsComeWithOptions() {
        #expect(ClaudeModes.session(project: nil, projectTitle: nil, kbRoot: "/kb").contains(ClaudeModes.askingRule))
    }

    @Test func aPlainListItAsksToPickFromIsAQuestionWithOptions() throws {
        let numbered = "I found two places it can go.\n\nWhich way should the cache go?\n\n1. Keep it in memory\n2. Write it to disk\n3. Both, memory first"
        let found = try #require(OpenQuestion.proseChoices(numbered))
        #expect(found.question == "Which way should the cache go?")
        #expect(found.options == ["Keep it in memory", "Write it to disk", "Both, memory first"])
        #expect(OpenQuestion.waitsOnUser(numbered))
        #expect(OpenQuestion.choices(numbered)?.options.count == 3)
        #expect(OpenQuestion.of(numbered) == nil)

        let colon = "Pick one of these:\n\n- **Memory**: fast, gone on restart\n- **Disk**: slower, kept"
        #expect(OpenQuestion.proseChoices(colon)?.options == ["Memory", "Disk"])

        let closing = "There are three ways:\n\n- A rewrite\n- A patch\n- Leave it\n\nWhich do you want?"
        #expect(OpenQuestion.proseChoices(closing)?.question == "Which do you want?")
        #expect(OpenQuestion.proseChoices(closing)?.options == ["A rewrite", "A patch", "Leave it"])
    }

    @Test func aListThatOnlyReportsIsNoQuestion() {
        #expect(OpenQuestion.proseChoices("Here is what I changed:\n\n- The login\n- The tests") == nil)
        #expect(OpenQuestion.proseChoices("Next steps:\n\n1. Build\n2. Ship") == nil)
        #expect(OpenQuestion.proseChoices("Here is what I changed:\n\n- The login\n- The tests\n\nAnything else?") == nil)
        #expect(OpenQuestion.proseChoices("Which one?\n\n- Only one") == nil)
        #expect(OpenQuestion.proseChoices("Done?\n\n- [x] Build\n- [ ] Ship") == nil)
        #expect(!OpenQuestion.waitsOnUser("Here is what I changed:\n\n- The login\n- The tests"))
        // A choices block keeps its own options.
        let block = "**Which?**\n\n```choices\nA (Recommended)\nB\n```"
        #expect(OpenQuestion.choices(block)?.options == ["A (Recommended)", "B"])
    }

    @Test func factoryCardsSayWhatTheirSessionDoes() {
        let working = FactoryCardState.of(active: true, lane: .working, session: .init(busy: true, activity: "Reading Login.kt"), paused: false)
        #expect(working.kind == .working && working.text == "Working: Reading Login.kt")
        #expect(FactoryCardState.of(active: true, lane: .working, session: .init(busy: false), paused: false).kind == .idle)
        #expect(FactoryCardState.of(active: true, lane: .working, session: .init(busy: false, running: false), paused: false).kind == .stopped)
        #expect(FactoryCardState.of(active: true, lane: .working, session: .init(busy: false, limitStopped: true), paused: false).kind == .limit)
        #expect(FactoryCardState.of(active: true, lane: .working, session: .init(busy: false), paused: true).kind == .paused)
        let asks = FactoryCardState.of(active: true, lane: .needsYou, session: .init(busy: false, needsYou: true), paused: false, waits: "Which cache?")
        #expect(asks.kind == .needsYou && asks.text == "Waits for you: Which cache?")
        #expect(FactoryCardState.of(active: true, lane: .review, session: .init(busy: false), paused: false, prOpen: true).text
            == "Waits for its pull request to be merged")
        #expect(FactoryCardState.of(active: false, lane: .done, session: nil, paused: false).kind == .done)
        #expect(FactoryCardState.of(active: true, lane: .working, session: nil, paused: false).kind == .stopped)
    }
}

import Foundation
import Testing
@testable import KBCore

@Suite struct PreviewAskTests {
    @Test func linkedImagesAndPagesBecomePreviews() {
        let text = """
        Here are the two icons: [Rounder](/tmp/icons/round.png) and ![Sharp](file:///tmp/icons/sharp%20one.svg).
        The page is at `~/work/app/mock/index.html`, docs at https://example.com/x.png and docs/notes.md.

        **Which do you like?**
        """
        let list = ChoicePreview.linked(in: text)
        #expect(list.map(\.title) == ["Rounder", "Sharp", "index"])
        #expect(list.map(\.path) == ["/tmp/icons/round.png", "/tmp/icons/sharp one.svg", "~/work/app/mock/index.html"])
    }

    @Test func aVisualQuestionWithNothingToSeeAsksOnce() {
        let q = "I made two versions of the splash screen.\n\n**Which design do you prefer?**\n\n```choices\nA\nB\n```"
        #expect(PreviewAsk.shouldAsk(reply: q, turnTag: nil, alreadyAsked: false, hasLinked: false))
        #expect(!PreviewAsk.shouldAsk(reply: q, turnTag: nil, alreadyAsked: true, hasLinked: false))
        #expect(!PreviewAsk.shouldAsk(reply: q, turnTag: nil, alreadyAsked: false, hasLinked: true))
        #expect(!PreviewAsk.shouldAsk(reply: q, turnTag: "preview-request-1", alreadyAsked: false, hasLinked: false))
        #expect(!PreviewAsk.shouldAsk(reply: q + "\n```previews\nA | /tmp/a.png\n```", turnTag: nil, alreadyAsked: false, hasLinked: false))
        #expect(!PreviewAsk.shouldAsk(reply: "Shall I push the branch?\n\n```choices\nYes\nNo\n```", turnTag: nil, alreadyAsked: false, hasLinked: false))
        #expect(!PreviewAsk.shouldAsk(reply: "The icon is done.", turnTag: nil, alreadyAsked: false, hasLinked: false))
        // A report that mentions art, ending with a question that isn't about it.
        let report = "The il 20 and il 9 illustrations are in neither app; I'll ask for them later.\n\nPlan review is waiting on the Android worktree.\n\n**How should I get the Android worktree?**\n\n```choices\nPull main first (Recommended)\nUse the fallback\n```"
        #expect(!PreviewAsk.shouldAsk(reply: report, turnTag: nil, alreadyAsked: false, hasLinked: false))
    }
}

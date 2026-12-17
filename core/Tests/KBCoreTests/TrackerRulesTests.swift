import Foundation
import Testing
@testable import KBCore

/// Rules for moving work items on the board: which one wins, never backwards, and what's asked.
struct TrackerRulesTests {
    let agile = [TrackerState(name: "New", category: "Proposed"), TrackerState(name: "Active", category: "InProgress"),
                 TrackerState(name: "In Review", category: "InProgress"), TrackerState(name: "Resolved", category: "Resolved"),
                 TrackerState(name: "Closed", category: "Completed"), TrackerState(name: "Removed", category: "Removed")]
    let scrum = [TrackerState(name: "New", category: "Proposed"), TrackerState(name: "Approved", category: "Proposed"),
                 TrackerState(name: "Committed", category: "InProgress"), TrackerState(name: "Done", category: "Completed")]

    @Test func theMostSpecificRuleWinsAndTiesGoToTheNewest() {
        let t0 = Date(timeIntervalSince1970: 0)
        let any = TrackerRule(id: "any", event: .start, action: .set("Active"), created: t0)
        let shop = TrackerRule(id: "shop", event: .start, scope: "shop", action: .leave, created: t0)
        let bugs = TrackerRule(id: "bugs", event: .start, type: "Bug", action: .set("Active"), created: t0)
        let hotfix = TrackerRule(id: "hotfix", event: .start, tag: "Hotfix", action: .set("In Review"), created: t0)
        let rules = TrackerRules(rules: [hotfix, bugs, shop, any])
        #expect(rules.rule(for: .start, scope: "shop", type: "Bug", tags: ["hotfix"])?.id == "hotfix")
        #expect(rules.rule(for: .start, scope: "shop", type: "bug", tags: [])?.id == "bugs")
        #expect(rules.rule(for: .start, scope: "shop", type: "pbi", tags: [])?.id == "shop")
        #expect(rules.rule(for: .start, scope: "web", type: "pbi", tags: [])?.id == "any")
        #expect(rules.rule(for: .merged, scope: "web", type: "pbi", tags: []) == nil)

        let newer = TrackerRule(id: "newer", event: .start, type: "Product Backlog Item", action: .leave, created: t0.addingTimeInterval(9))
        let older = TrackerRule(id: "older", event: .start, scope: "shop", action: .leave, created: t0)
        #expect(TrackerRules(rules: [newer, older]).rule(for: .start, scope: "shop", type: "pbi", tags: [])?.id == "newer")
        let tie = TrackerRule(id: "tie", event: .start, type: "pbi", action: .ask, created: t0.addingTimeInterval(20))
        #expect(TrackerRules(rules: [tie, newer]).rule(for: .start, scope: "x", type: "Product Backlog Item", tags: [])?.id == "tie")
    }

    @Test func aRuleNeverMovesAnItemBackwards() {
        let active = TrackerRule(event: .start, action: .set("Active"))
        #expect(TrackerRules.decide(.start, rule: active, current: "New", states: agile, type: "Bug") == .move("Active"))
        #expect(TrackerRules.decide(.start, rule: active, current: "Resolved", states: agile, type: "Bug") == .nothing)
        #expect(TrackerRules.decide(.start, rule: active, current: "Active", states: agile, type: "Bug") == .nothing)
        #expect(TrackerRules.decide(.start, rule: active, current: "In Review", states: agile, type: "Bug") == .nothing)
        let review = TrackerRule(event: .pr, action: .set("in review"))
        #expect(TrackerRules.decide(.pr, rule: review, current: "Active", states: agile, type: "Bug") == .move("In Review"))
        #expect(TrackerRules.decide(.pr, rule: TrackerRule(event: .pr, action: .leave), current: "New", states: agile, type: "Bug") == .leave)
    }

    @Test func aStateTheTypeDoesntHaveTurnsIntoAnAsk() {
        let rule = TrackerRule(event: .merged, type: "Product Backlog Item", action: .set("Resolved"))
        guard case .ask(let reason?) = TrackerRules.decide(.merged, rule: rule, current: "Committed", states: scrum, type: "Product Backlog Item") else {
            Issue.record("expected an ask with a reason")
            return
        }
        #expect(reason.contains("PBIs have no state Resolved"))
    }

    @Test func noRuleAsksWithTheUsualSuggestionUnlessThereIsNothingToMove() {
        #expect(TrackerRules.decide(.start, rule: nil, current: "New", states: agile, type: "Bug") == .ask(reason: nil))
        #expect(TrackerRules.suggestion(.start, current: "Approved", states: scrum) == "Committed")
        #expect(TrackerRules.decide(.start, rule: nil, current: "Active", states: agile, type: "Bug") == .nothing)
        #expect(TrackerRules.suggestion(.pr, current: "Active", states: agile) == "In Review")
        #expect(TrackerRules.suggestion(.pr, current: "New", states: scrum) == "Committed")
        #expect(TrackerRules.suggestion(.pr, current: "Committed", states: scrum) == nil)
        #expect(TrackerRules.decide(.pr, rule: nil, current: "Committed", states: scrum, type: "pbi") == .ask(reason: nil))
        #expect(TrackerRules.suggestion(.merged, current: "In Review", states: agile) == "Resolved")
        #expect(TrackerRules.suggestion(.merged, current: "Committed", states: scrum) == "Done")
        #expect(TrackerRules.decide(.merged, rule: nil, current: "Done", states: scrum, type: "pbi") == .nothing)
        #expect(TrackerRules.suggestion(.start, current: "To Do", states: []) == "In Progress")
        #expect(TrackerRules.suggestion(.start, current: "In Progress", states: []) == nil)
    }

    @Test func rulesRoundTripThroughJSON() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tracker-rules-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        var rules = TrackerRules()
        rules.put(TrackerRule(id: "a", event: .start, scope: "shop", type: "Bug", action: .set("Active"), created: at))
        rules.put(TrackerRule(id: "b", event: .merged, tag: "hotfix", action: .leave, created: at))
        rules.put(TrackerRule(id: "c", event: .pr, action: .ask, created: at))
        try rules.save(to: url)
        #expect(TrackerRules.load(from: url) == rules)
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains(#""action" : "set""#) && text.contains(#""state" : "Active""#))

        rules.put(TrackerRule(id: "d", event: .start, scope: "shop", type: "bug", action: .leave, created: at))
        #expect(rules.rules.map(\.id) == ["b", "c", "d"], "the same items and event: the new rule replaces the old")
        rules.remove("c")
        #expect(rules.rules.map(\.id) == ["b", "d"])
    }

    @Test func rulesReadAsSentences() {
        let r = TrackerRule(event: .start, scope: "shop", type: "Bug", action: .set("Active"))
        #expect(r.sentence(scopeTitle: "Shop") == "When **work starts** on a **Bug** in **Shop** → **Move to Active**")
        let any = TrackerRule(event: .merged, tag: "hotfix", action: .leave)
        #expect(any.sentence(scopeTitle: nil) == "When **the pull request is merged** for **any item** tagged **hotfix** in **any project** → **Leave it**")
        #expect(TrackerRules.plural("pbi") == "PBIs" && TrackerRules.plural("User Story") == "User Stories" && TrackerRules.plural("Bug") == "Bugs")
    }

    @Test func theAskSaysWhatHappenedAndSettlesWhenTheBoardMoves() {
        let ask = TrackerAsk(workItem: 4211, title: "Apple Pay in checkout", type: "Product Backlog Item", event: .start, current: "New",
                             suggested: "Committed", states: scrum, tags: ["web"], scope: "shop", scopeTitle: "Shop", tracker: "Azure DevOps")
        #expect(ask.question == "Implementation started on #4211 “Apple Pay in checkout” (Product Backlog Item, New in Azure DevOps). Move it on the board?")
        #expect(ask.rememberTitle(tag: nil) == "Every time for PBIs in Shop")
        #expect(ask.rememberTitle(tag: "web") == "Every time for PBIs tagged web in Shop")
        #expect(!ask.settled(by: "New") && !ask.settled(by: "Approved"))
        #expect(ask.settled(by: "Committed") && ask.settled(by: "Done"))
        #expect(ask.otherStates == ["Approved", "Committed", "Done"])
        let saved = ask.rule(.set("Committed"), tag: "web")
        #expect(saved.event == .start && saved.scope == "shop" && saved.type == "Product Backlog Item" && saved.tag == "web")
    }
}

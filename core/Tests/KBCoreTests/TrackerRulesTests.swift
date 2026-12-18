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

    // MARK: Board columns

    /// A Bug's states and the Android team's board: Active and In PR both keep it In Progress.
    let bugStates = [TrackerState(name: "New", category: "Proposed"), TrackerState(name: "In Progress", category: "InProgress"),
                     TrackerState(name: "Resolved", category: "Resolved"), TrackerState(name: "Done", category: "Completed")]
    let board = [TrackerColumn(name: "New", state: "New"), TrackerColumn(name: "Active", state: "In Progress"),
                 TrackerColumn(name: "In PR", state: "In Progress"), TrackerColumn(name: "Resolved", state: "Resolved"),
                 TrackerColumn(name: "Closed", state: "Done")]

    @Test func aColumnRuleMovesForwardByColumnOrderOnly() {
        let inPR = TrackerRule(event: .pr, type: "Bug", action: .column("in pr"))
        func decide(_ event: TrackerEvent, _ rule: TrackerRule, _ state: String, _ column: String?) -> TrackerDecision {
            TrackerRules.decide(event, rule: rule, current: state, states: bugStates, type: "Bug", column: column, columns: board)
        }
        #expect(decide(.pr, inPR, "In Progress", "Active") == .moveColumn("In PR"))
        #expect(decide(.pr, inPR, "In Progress", "In PR") == .nothing)
        #expect(decide(.pr, inPR, "Resolved", "Resolved") == .nothing)
        #expect(decide(.pr, inPR, "Resolved", nil) == .nothing, "never to a state it is past")
        #expect(decide(.pr, inPR, "In Progress", nil) == .moveColumn("In PR"), "the column unknown: the state it keeps decides")

        let active = TrackerRule(event: .start, type: "Bug", action: .column("Active"))
        #expect(decide(.start, active, "New", "New") == .moveColumn("Active"))
        #expect(decide(.start, active, "In Progress", "In PR") == .moveColumn("Active"), "work starting again goes back within its state")
        #expect(decide(.start, active, "Resolved", "Resolved") == .nothing, "but never to an earlier state")
        #expect(decide(.pr, TrackerRule(event: .pr, action: .column("Active")), "In Progress", "In PR") == .nothing)
    }

    @Test func aMissingColumnTurnsIntoAnAsk() {
        let rule = TrackerRule(event: .pr, type: "Bug", action: .column("Testing"))
        guard case .ask(let reason?) = TrackerRules.decide(.pr, rule: rule, current: "In Progress", states: bugStates, type: "Bug",
                                                            column: "Active", columns: board) else {
            Issue.record("expected an ask with a reason")
            return
        }
        #expect(reason.contains("the board has no Testing column for Bugs"))
        guard case .ask(let unknown?) = TrackerRules.decide(.pr, rule: rule, current: "In Progress", states: bugStates, type: "Bug") else {
            Issue.record("expected an ask without a board")
            return
        }
        #expect(unknown.contains("aren't known"))
    }

    @Test func suggestionsFollowTheBoardForEachEvent() {
        #expect(TrackerRules.suggestedColumn(.start, current: "New", column: "New", states: bugStates, columns: board) == "Active")
        #expect(TrackerRules.suggestedColumn(.start, current: "In Progress", column: "Active", states: bugStates, columns: board) == nil)
        #expect(TrackerRules.suggestedColumn(.pr, current: "In Progress", column: "Active", states: bugStates, columns: board) == "In PR")
        #expect(TrackerRules.suggestedColumn(.pr, current: "In Progress", column: "In PR", states: bugStates, columns: board) == nil)
        #expect(TrackerRules.suggestedColumn(.pr, current: "In Progress", column: "Active", states: bugStates, columns: []) == nil)
        #expect(TrackerRules.suggestedColumn(.merged, current: "In Progress", column: "In PR", states: bugStates, columns: board) == nil)
        #expect(TrackerRules.suggestion(.pr, current: "In Progress", states: bugStates) == nil, "no review state: the column carries it")
        let codeReview = [TrackerColumn(name: "Doing", state: "In Progress"), TrackerColumn(name: "Code Review", state: "In Progress")]
        #expect(TrackerRules.suggestedColumn(.pr, current: "In Progress", column: "Doing", states: bugStates, columns: codeReview) == "Code Review")

        #expect(TrackerRules.suggestion(.merged, current: "In Progress", states: bugStates) == "Resolved")
        #expect(TrackerRules.suggestion(.merged, current: "Resolved", states: bugStates) == nil, "never Done when Resolved exists")
        #expect(TrackerRules.suggestion(.merged, current: "Resolved", states: agile) == nil)

        // #7311: a pull request for a Bug already in In PR asks nothing.
        #expect(TrackerRules.decide(.pr, rule: nil, current: "In Progress", states: bugStates, type: "Bug", column: "In PR", columns: board) == .nothing)
        #expect(TrackerRules.decide(.pr, rule: nil, current: "In Progress", states: bugStates, type: "Bug", column: "Active", columns: board) == .ask(reason: nil))
        #expect(TrackerRules.decide(.pr, rule: nil, current: "Resolved", states: bugStates, type: "Bug", column: nil, columns: board) == .nothing)
    }

    @Test func theAskSettlesByColumnAndOffersColumnsFirst() {
        let ask = TrackerAsk(workItem: 7311, title: "Snackbar disappears", type: "Bug", event: .pr, current: "In Progress",
                             suggested: nil, states: bugStates, tags: ["Android"], scope: "android", scopeTitle: "Android",
                             tracker: "Azure DevOps", column: "Active", columns: board, suggestedColumn: "In PR")
        #expect(ask.headline == "Move #7311 on the board?")
        #expect(ask.whereItIs == "Bug · In Progress · column Active · Azure DevOps")
        #expect(ask.happening == "A pull request was made")
        #expect(ask.primary == .column("In PR", keeps: "In Progress") && ask.primary?.title == "Move to In PR (stays In Progress)")
        #expect(ask.question.contains("(Bug, In Progress in Azure DevOps, in the Active column)"))
        #expect(ask.otherColumns.map(\.name) == ["New", "In PR", "Resolved", "Closed"])
        #expect(!ask.settled(by: "In Progress", column: "Active"))
        #expect(ask.settled(by: "In Progress", column: "In PR"))
        #expect(ask.settled(by: "Resolved", column: "Resolved"))
        #expect(ask.settled(by: "Resolved"), "past it by state alone")
        #expect(!ask.settled(by: "In Progress"))

        let start = TrackerAsk(workItem: 1, title: "", type: "Bug", event: .start, current: "New", suggested: "In Progress",
                               states: bugStates, tags: [], scope: "a", scopeTitle: "A", tracker: "Azure DevOps",
                               column: "New", columns: board, suggestedColumn: "Active")
        #expect(start.primary?.title == "Move to Active")
        #expect(TrackerAsk(workItem: 1, title: "", type: "Bug", event: .merged, current: "In Progress", suggested: "Resolved",
                           states: bugStates, tags: [], scope: "a", scopeTitle: "A", tracker: "Azure DevOps").primary?.title == "Set to Resolved")
    }

    @Test func columnRulesRoundTripAndReadAsSentences() throws {
        let rule = TrackerRule(id: "c", event: .pr, scope: "android", type: "Bug", action: .column("In PR"), created: Date(timeIntervalSince1970: 0))
        #expect(rule.sentence(scopeTitle: "Android", columns: board)
            == "When **a pull request is made** for a **Bug** in **Android** → **Move to the In PR column** (stays In Progress)")
        #expect(rule.sentence(scopeTitle: "Android") == "When **a pull request is made** for a **Bug** in **Android** → **Move to the In PR column**")
        let data = try TrackerRules.encoder.encode(TrackerRules(rules: [rule]))
        #expect(String(decoding: data, as: UTF8.self).contains(#""column" : "In PR""#))
        #expect(try TrackerRules.decoder.decode(TrackerRules.self, from: data).rules == [rule])

        let old = #"{"workItem": 1, "title": "", "type": "Bug", "event": "pr", "current": "Active", "states": [], "tags": [], "scope": "a", "scopeTitle": "A", "tracker": "Azure DevOps"}"#
        let decoded = try JSONDecoder().decode(TrackerAsk.self, from: Data(old.utf8))
        #expect(decoded.columns.isEmpty && decoded.column == nil && decoded.suggestedColumn == nil, "asks saved before columns still load")
    }

    // MARK: Options for cards that don't know trackerAsk

    @Test func theAskAsOptionsIsItsPrimaryThenLeaveIt() {
        let ask = TrackerAsk(workItem: 7311, title: "Snackbar", type: "Bug", event: .pr, current: "In Progress", suggested: nil,
                             states: bugStates, tags: [], scope: "a", scopeTitle: "A", tracker: "Azure DevOps",
                             column: "Active", columns: board, suggestedColumn: "In PR")
        #expect(ask.options == ["Move to In PR (stays In Progress)", "Leave it"])
        #expect(ask.choice(answering: "Move to In PR (stays In Progress)") == .column("In PR"))
        #expect(ask.choice(answering: "leave it.") == .leave)
        #expect(ask.choice(answering: "yes") == .column("In PR"))
        #expect(ask.choice(answering: "Ja, flyt den") == .column("In PR"))
        #expect(ask.choice(answering: "ok, do it please") == .column("In PR"))
        #expect(ask.choice(answering: "move it") == .column("In PR"))
        #expect(ask.choice(answering: "No") == .leave)
        #expect(ask.choice(answering: "nej tak") == .leave)
        #expect(ask.choice(answering: "don't move it") == .leave)
        #expect(ask.choice(answering: "move it to Resolved") == .column("Resolved"), "a column named on its own")
        #expect(ask.choice(answering: "In PR") == .column("In PR"))
        #expect(ask.choice(answering: "yes", words: false) == nil, "words only when nothing else is asked")
        #expect(ask.choice(answering: "Leave it", words: false) == .leave, "an option is always an option")
        #expect(ask.choice(answering: "Yes, and also fix the failing test") == nil)
        #expect(ask.choice(answering: "Can you check the logs first?") == nil)

        let merged = TrackerAsk(workItem: 1, title: "", type: "Bug", event: .merged, current: "In Progress", suggested: "Resolved",
                                states: bugStates, tags: [], scope: "a", scopeTitle: "A", tracker: "Azure DevOps")
        #expect(merged.options == ["Set to Resolved", "Leave it"])
        #expect(merged.choice(answering: "sure") == .state("Resolved"))
    }

    @Test func withoutASuggestionTheOptionsAreItsNextStates() {
        let ask = TrackerAsk(workItem: 7, title: "", type: "Bug", event: .pr, current: "In Progress", suggested: nil,
                             states: bugStates + [TrackerState(name: "Removed", category: "Removed")], tags: [], scope: "a",
                             scopeTitle: "A", tracker: "Azure DevOps")
        #expect(ask.options == ["Set to Resolved", "Set to Done", "Leave it"])
        #expect(ask.choice(answering: "Set to Done") == .state("Done"))
        #expect(ask.choice(answering: "yes") == nil, "yes to two moves says neither")
        #expect(ask.choice(answering: "no") == .leave)

        let one = TrackerAsk(workItem: 7, title: "", type: "Bug", event: .pr, current: "Resolved", suggested: nil, states: bugStates,
                             tags: [], scope: "a", scopeTitle: "A", tracker: "Azure DevOps")
        #expect(one.options == ["Set to Done", "Leave it"])
        #expect(one.choice(answering: "yes") == .state("Done"), "yes to the only move")

        let columnsOnly = TrackerAsk(workItem: 7, title: "", type: "Bug", event: .pr, current: "In Progress", suggested: nil, states: [],
                                     tags: [], scope: "a", scopeTitle: "A", tracker: "Azure DevOps", column: "Active", columns: board)
        #expect(columnsOnly.options == ["Move to In PR", "Move to Resolved", "Move to Closed", "Leave it"])
    }

    @Test func yesAndNoAreOnlyClearOnes() {
        for yes in ["yes", "Yes!", "ja", "ok", "okay thanks", "sure", "move it", "do it", "go ahead", "yes please", "ja tak", "gør det"] {
            #expect(TrackerAsk.yesOrNo(yes) == true, "\(yes)")
        }
        for no in ["no", "Nope.", "nej", "leave it", "don't", "do not move it", "leave it as it is", "not now", "keep it where it is", "lad den være"] {
            #expect(TrackerAsk.yesOrNo(no) == false, "\(no)")
        }
        for other in ["", "maybe", "yes but first run the tests", "no idea what that is", "ok leave it", "what does this mean?"] {
            #expect(TrackerAsk.yesOrNo(other) == nil, "\(other)")
        }
    }

    @Test func anItemInAReviewColumnOfABoardThatCouldntBeReadIsNotAskedAbout() {
        #expect(TrackerRules.decide(.pr, rule: nil, current: "In Progress", states: bugStates, type: "Bug", column: "In PR", columns: []) == .nothing)
        #expect(TrackerRules.decide(.pr, rule: nil, current: "In Progress", states: bugStates, type: "Bug", column: "Code Review", columns: []) == .nothing)
        #expect(TrackerRules.decide(.pr, rule: nil, current: "In Progress", states: bugStates, type: "Bug", column: "Active", columns: []) == .ask(reason: nil))
        let ask = TrackerAsk(workItem: 7, title: "", type: "Bug", event: .pr, current: "In Progress", suggested: nil, states: bugStates,
                             tags: [], scope: "a", scopeTitle: "A", tracker: "Azure DevOps", column: "Active")
        #expect(ask.settled(by: "In Progress", column: "In PR"), "the board got it to its review column")
        #expect(!ask.settled(by: "In Progress", column: "Active"))
    }
}

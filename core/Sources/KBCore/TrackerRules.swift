import Foundation

/// What happens to a work item that MindWheel moves on the board.
public enum TrackerEvent: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Implementation starts on it (Implement, a factory's start).
    case start
    /// A pull request for it is made or linked.
    case pr
    /// Its last open pull request is merged.
    case merged

    public var id: String { rawValue }

    /// "When work starts", as a rule's sentence and a picker say it.
    public var title: String {
        switch self {
        case .start: "Work starts"
        case .pr: "A pull request is made"
        case .merged: "The pull request is merged"
        }
    }

    /// The words between the event and the item in a rule's sentence: "work starts **on** a Bug".
    var preposition: String { self == .start ? "on" : "for" }
}

/// One of a work item type's states, with Azure DevOps's category for it (Proposed, InProgress, Resolved, Completed,
/// Removed).
public struct TrackerState: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var category: String

    public init(name: String, category: String) {
        self.name = name
        self.category = category
    }

    public static let categories = ["Proposed", "InProgress", "Resolved", "Completed", "Removed"]

    /// Where a category stands from New to Removed; an unknown one counts as in progress.
    public static func rank(_ category: String) -> Int { categories.firstIndex(of: category) ?? 1 }

    /// The category a state's name suggests, for trackers whose states aren't known (Jira through Claude).
    public static func guessCategory(_ name: String) -> String {
        switch name.lowercased() {
        case "new", "approved", "to do", "todo", "proposed", "open", "backlog": "Proposed"
        case "resolved": "Resolved"
        case "done", "closed", "completed": "Completed"
        case "removed": "Removed"
        default: "InProgress"
        }
    }
}

/// A column of an Azure DevOps board, with the state it keeps an item of one type in. Several columns can share a
/// state (Active and In PR, both In Progress).
public struct TrackerColumn: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var state: String

    public init(name: String, state: String) {
        self.name = name
        self.state = state
    }
}

/// How a rule moves an item: to a state, to a board column, by asking the user, or not at all.
public enum TrackerAction: Equatable, Hashable, Sendable {
    case set(String)
    case column(String)
    case ask
    case leave

    public var kind: String {
        switch self {
        case .set: "set"
        case .column: "column"
        case .ask: "ask"
        case .leave: "leave"
        }
    }

    public var title: String {
        switch self {
        case .set(let s): "Move to \(s)"
        case .column(let c): "Move to the \(c) column"
        case .ask: "Ask me"
        case .leave: "Leave it"
        }
    }
}

/// When an event happens to a work item, what to do with it on the board. Fields left nil match anything.
public struct TrackerRule: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var event: TrackerEvent
    /// A project (scope) id, or nil for all projects.
    public var scope: String?
    /// A work item type's name (Bug, Product Backlog Item, User Story…), or nil for any.
    public var type: String?
    /// A tag the item must carry, or nil.
    public var tag: String?
    public var action: TrackerAction
    public var created: Date

    public init(id: String = UUID().uuidString.lowercased(), event: TrackerEvent, scope: String? = nil, type: String? = nil,
                tag: String? = nil, action: TrackerAction, created: Date = Date()) {
        self.id = id
        self.event = event
        self.scope = scope.flatMap { $0.isEmpty ? nil : $0 }
        self.type = type.flatMap { $0.isEmpty ? nil : $0 }
        self.tag = tag.flatMap { $0.isEmpty ? nil : $0 }
        self.action = action
        self.created = created
    }

    enum CodingKeys: String, CodingKey { case id, event, scope, type, tag, action, state, column, created }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        event = try c.decode(TrackerEvent.self, forKey: .event)
        scope = try c.decodeIfPresent(String.self, forKey: .scope)
        type = try c.decodeIfPresent(String.self, forKey: .type)
        tag = try c.decodeIfPresent(String.self, forKey: .tag)
        created = try c.decodeIfPresent(Date.self, forKey: .created) ?? .distantPast
        switch try c.decode(String.self, forKey: .action) {
        case "set": action = .set(try c.decode(String.self, forKey: .state))
        case "column": action = .column(try c.decode(String.self, forKey: .column))
        case "leave": action = .leave
        default: action = .ask
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(event, forKey: .event)
        try c.encodeIfPresent(scope, forKey: .scope)
        try c.encodeIfPresent(type, forKey: .type)
        try c.encodeIfPresent(tag, forKey: .tag)
        try c.encode(action.kind, forKey: .action)
        if case .set(let s) = action { try c.encode(s, forKey: .state) }
        if case .column(let col) = action { try c.encode(col, forKey: .column) }
        try c.encode(created, forKey: .created)
    }

    /// Whether it applies to an item, and how closely: a tag counts most, then the type, then the project.
    public func score(event: TrackerEvent, scope: String, type: String, tags: [String]) -> Int? {
        guard self.event == event else { return nil }
        var score = 0
        if let s = self.scope { guard s == scope else { return nil }; score += 1 }
        if let t = self.type { guard TrackerRules.sameType(t, type) else { return nil }; score += 2 }
        if let g = tag {
            guard tags.contains(where: { $0.caseInsensitiveCompare(g) == .orderedSame }) else { return nil }
            score += 4
        }
        return score
    }

    /// Who it is for, in a few words: "PBIs tagged hotfix in Shop", "every item in all projects".
    public func subject(scopeTitle: String?) -> String {
        (type.map(TrackerRules.plural) ?? "every item") + (tag.map { " tagged \($0)" } ?? "")
            + " in " + (scope == nil ? "all projects" : scopeTitle ?? scope!)
    }

    /// The rule as a sentence, in Markdown: "When **work starts** on a **Bug** in **Shop** → **Move to Active**", or
    /// for a column, with the state it keeps when the board's `columns` are known: "→ **Move to the In PR column**
    /// (stays In Progress)".
    public func sentence(scopeTitle: String?, columns: [TrackerColumn] = []) -> String {
        let item = type.map { "\(TrackerRules.article($0)) **\(TrackerRules.short($0))**" } ?? "**any item**"
        let tagged = tag.map { " tagged **\($0)**" } ?? ""
        let place = scope == nil ? "in **any project**" : "in **\(scopeTitle ?? scope!)**"
        var keeps = ""
        if case .column(let name) = action, let col = columns.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            keeps = event == .pr ? " (stays \(col.state))" : " (\(col.state))"
        }
        return "When **\(event.title.lowercased())** \(event.preposition) \(item)\(tagged) \(place) → **\(action.title)**\(keeps)"
    }
}

/// What to do about an event on an item, once its rule and states are known.
public enum TrackerDecision: Equatable, Sendable {
    /// Move it there: forward, and a state its type has.
    case move(String)
    /// Move it to this column of its board: forward, and a column the board has.
    case moveColumn(String)
    /// Ask the user, saying why when a rule couldn't be followed.
    case ask(reason: String?)
    case leave
    /// It is already where the rule or the suggestion would take it, or past it.
    case nothing
}

/// The user's rules for moving work items on their boards as work starts, gets a pull request and is merged; kept in
/// one file per MindWheel instance. No rule means ask.
public struct TrackerRules: Codable, Equatable, Sendable {
    public var version = 1
    public var rules: [TrackerRule]

    public init(rules: [TrackerRule] = []) {
        self.rules = rules
    }

    /// The most specific rule for an item: a tag beats a type, which beats a project; a tie goes to the newest.
    public func rule(for event: TrackerEvent, scope: String, type: String, tags: [String]) -> TrackerRule? {
        var best: (score: Int, index: Int, rule: TrackerRule)?
        for (i, r) in rules.enumerated() {
            guard let s = r.score(event: event, scope: scope, type: type, tags: tags) else { continue }
            if let b = best, (b.score, b.rule.created, b.index) >= (s, r.created, i) { continue }
            best = (s, i, r)
        }
        return best?.rule
    }

    /// Adds a rule, or replaces the one with its id, or the one for exactly the same items and event.
    public mutating func put(_ rule: TrackerRule) {
        if let i = rules.firstIndex(where: { $0.id == rule.id }) {
            rules[i] = rule
            return
        }
        rules.removeAll { $0.event == rule.event && $0.scope == rule.scope && $0.tag?.lowercased() == rule.tag?.lowercased()
            && Self.sameType($0.type ?? "", rule.type ?? "") }
        rules.append(rule)
    }

    public mutating func remove(_ id: String) { rules.removeAll { $0.id == id } }

    public static func load(from url: URL) -> TrackerRules {
        guard let data = try? Data(contentsOf: url) else { return TrackerRules() }
        return (try? decoder.decode(TrackerRules.self, from: data)) ?? TrackerRules()
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.encoder.encode(self).write(to: url, options: .atomic)
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    // MARK: Types

    /// "pbi" (as My Work says it) and "Product Backlog Item" are the same type.
    public static func typeKey(_ type: String) -> String {
        let k = type.lowercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "_" }
        return k == "pbi" ? "productbacklogitem" : k
    }

    public static func sameType(_ a: String, _ b: String) -> Bool { typeKey(a) == typeKey(b) }

    /// The type's name as people say it: "PBI" for a Product Backlog Item.
    public static func short(_ type: String) -> String {
        if typeKey(type) == "productbacklogitem" { return "PBI" }
        return type.count <= 4 && type == type.lowercased() ? type.capitalized : type
    }

    /// "Bugs", "PBIs", "User Stories".
    public static func plural(_ type: String) -> String {
        let s = short(type)
        if s == "PBI" { return "PBIs" }
        if s.hasSuffix("y"), let last = s.dropLast().last, !"aeiou".contains(last.lowercased()) { return s.dropLast() + "ies" }
        return s.hasSuffix("s") ? s : s + "s"
    }

    static func article(_ type: String) -> String {
        let s = short(type)
        return "aeiou".contains(s.prefix(1).lowercased()) ? "an" : "a"
    }

    // MARK: States

    /// Where a state stands in the type's workflow: its category first, then its place in the list.
    static func position(_ name: String, in states: [TrackerState]) -> (Int, Int)? {
        guard let i = states.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return nil }
        return (TrackerState.rank(states[i].category), i)
    }

    /// Moving from `current` to `target` goes forward: a later category, or later in the same one. With unknown
    /// states, a guess from the names.
    public static func isForward(_ target: String, from current: String, states: [TrackerState]) -> Bool {
        if target.caseInsensitiveCompare(current) == .orderedSame { return false }
        if states.isEmpty {
            return TrackerState.rank(TrackerState.guessCategory(target)) > TrackerState.rank(TrackerState.guessCategory(current))
        }
        guard let to = position(target, in: states) else { return false }
        guard let from = position(current, in: states) else { return true }
        return to > from
    }

    static func category(_ name: String, in states: [TrackerState]) -> String {
        states.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.category ?? TrackerState.guessCategory(name)
    }

    /// The state to offer first when asking: in progress as work starts; a review state such as In PR or Code Review
    /// for a pull request; Resolved, else Done or Closed, once it is merged (never Done when the type has Resolved).
    /// Nil when the item is there or past it, or (for a pull request) when the type has no such state.
    public static func suggestion(_ event: TrackerEvent, current: String, states: [TrackerState]) -> String? {
        let candidates: [String]
        if states.isEmpty {
            let now = TrackerState.rank(TrackerState.guessCategory(current))
            switch event {
            case .start: return now == 0 ? "In Progress" : nil
            case .pr: return now < 2 && current.caseInsensitiveCompare("In Review") != .orderedSame ? "In Review" : nil
            case .merged: return now < 3 ? "Done" : nil
            }
        } else {
            switch event {
            case .start:
                guard TrackerState.rank(category(current, in: states)) == 0 else { return nil }
                candidates = states.filter { $0.category == "InProgress" }.map(\.name)
            case .pr:
                let names = states.map(\.name)
                let review = names.filter { n in
                    let l = n.lowercased()
                    return l == "in pr" || l.contains("review") || l.contains("pull request")
                }
                candidates = review + names.filter { $0.lowercased() == "committed" }
            case .merged:
                // Never Done when the type has Resolved: testers move it to Done.
                let resolved = states.filter { $0.category == "Resolved" }.map(\.name)
                candidates = resolved.isEmpty ? states.filter { $0.category == "Completed" }.map(\.name) : resolved
            }
        }
        return candidates.first { isForward($0, from: current, states: states) }
    }

    // MARK: Columns

    public static func columnIndex(_ name: String, in columns: [TrackerColumn]) -> Int? {
        columns.firstIndex { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// The board's column for pull requests: one named In PR, In Review, Code Review, PR or Review.
    public static func reviewColumn(_ columns: [TrackerColumn]) -> TrackerColumn? {
        columns.first { c in
            let l = c.name.lowercased().trimmingCharacters(in: .whitespaces)
            return l == "pr" || l == "in pr" || l.contains("review") || l.contains("pull request")
        }
    }

    /// Moving an item in `column` (nil: not known) and `state` to the `target` column goes forward: a later column, and
    /// never to a state the item is past. Work starting again (`restart`) may go back to an earlier column of the same
    /// state, never to an earlier state. Without the item's column, the column's state decides.
    public static func isForwardColumn(_ target: String, from column: String?, state: String, columns: [TrackerColumn],
                                       states: [TrackerState], restart: Bool = false) -> Bool {
        guard let to = columnIndex(target, in: columns) else { return false }
        let keeps = columns[to].state
        let sameState = keeps.caseInsensitiveCompare(state) == .orderedSame
        if !sameState, !state.isEmpty, isForward(state, from: keeps, states: states) { return false }
        if let column, let from = columnIndex(column, in: columns) {
            return to > from || (restart && to < from && sameState)
        }
        return sameState || state.isEmpty || isForward(keeps, from: state, states: states)
    }

    /// The column to offer first when asking, when the board's columns are known: as work starts, the first column of
    /// the in-progress state `suggestion` gives; for a pull request, the board's review column (`reviewColumn`), which
    /// keeps the state. Nil once merged (a state then), or when the item is in that column or past it.
    public static func suggestedColumn(_ event: TrackerEvent, current: String, column: String?, states: [TrackerState],
                                       columns: [TrackerColumn]) -> String? {
        guard !columns.isEmpty else { return nil }
        switch event {
        case .start:
            guard let state = suggestion(.start, current: current, states: states) else { return nil }
            return columns.first { $0.state.caseInsensitiveCompare(state) == .orderedSame }
                .flatMap { isForwardColumn($0.name, from: column, state: current, columns: columns, states: states) ? $0.name : nil }
        case .pr:
            guard let review = reviewColumn(columns),
                  isForwardColumn(review.name, from: column, state: current, columns: columns, states: states) else { return nil }
            return review.name
        case .merged:
            return nil
        }
    }

    /// The item is in the board's review column or past it, where a pull request would take it. When the board's
    /// columns aren't known (it couldn't be read), an item whose own column is named like a review column is there.
    static func pastReview(column: String?, state: String, columns: [TrackerColumn], states: [TrackerState]) -> Bool {
        guard let review = reviewColumn(columns), let r = columnIndex(review.name, in: columns) else {
            guard columns.isEmpty, let column else { return false }
            return reviewColumn([TrackerColumn(name: column, state: state)]) != nil
        }
        if let column, let at = columnIndex(column, in: columns) { return at >= r }
        return isForward(state, from: review.state, states: states)
    }

    /// What to do about an event, given the rule that matched (nil: none did), the item's states (empty when they
    /// aren't known), and its board's columns and the column it is in (empty and nil when there is no board). A rule
    /// never moves an item backwards, and one naming a state the type or a column the board doesn't have asks.
    public static func decide(_ event: TrackerEvent, rule: TrackerRule?, current: String, states: [TrackerState],
                              type: String, column: String? = nil, columns: [TrackerColumn] = []) -> TrackerDecision {
        switch rule?.action {
        case .leave?:
            return .leave
        case .column(let target)?:
            guard let col = columns.first(where: { $0.name.caseInsensitiveCompare(target) == .orderedSame }) else {
                return .ask(reason: columns.isEmpty
                    ? "Your rule says Move to the \(target) column, but the board's columns for \(plural(type)) aren't known here."
                    : "Your rule says Move to the \(target) column, but the board has no \(target) column for \(plural(type)).")
            }
            return isForwardColumn(col.name, from: column, state: current, columns: columns, states: states, restart: event == .start)
                ? .moveColumn(col.name) : .nothing
        case .set(let target)?:
            // Unknown states: the session that moves it is told to leave it where it is when it is there or past it.
            if states.isEmpty { return target.caseInsensitiveCompare(current) == .orderedSame ? .nothing : .move(target) }
            guard let canonical = states.first(where: { $0.name.caseInsensitiveCompare(target) == .orderedSame })?.name else {
                return .ask(reason: "Your rule says Move to \(target), but \(plural(type)) have no state \(target) here.")
            }
            return isForward(canonical, from: current, states: states) ? .move(canonical) : .nothing
        case .ask?, nil:
            if event == .pr, pastReview(column: column, state: current, columns: columns, states: states) { return .nothing }
            if suggestion(event, current: current, states: states) != nil
                || suggestedColumn(event, current: current, column: column, states: states, columns: columns) != nil {
                return .ask(reason: nil)
            }
            let stillOpen = TrackerState.rank(category(current, in: states)) < TrackerState.rank("Resolved")
            return event == .pr && stillOpen ? .ask(reason: nil) : .nothing
        }
    }
}

/// A session's question about moving its work item on the board, shown as a card until answered or until the board
/// moves on by itself.
public struct TrackerAsk: Codable, Equatable, Sendable {
    public var workItem: Int
    public var title: String
    public var type: String
    public var event: TrackerEvent
    /// Its state when asked.
    public var current: String
    public var suggested: String?
    public var states: [TrackerState]
    public var tags: [String]
    public var scope: String
    public var scopeTitle: String
    /// The tracker's name: Azure DevOps, Jira, MindWheel.
    public var tracker: String
    /// Why it asks although a rule matched.
    public var reason: String?
    /// Its board column when asked, when the board is known.
    public var column: String?
    /// Its board's columns in order, each with the state it keeps this type in; empty without a board.
    public var columns: [TrackerColumn]
    /// The column to offer first; when set, the primary action moves the column, and `suggested` stays the state's.
    public var suggestedColumn: String?

    public init(workItem: Int, title: String, type: String, event: TrackerEvent, current: String, suggested: String?,
                states: [TrackerState], tags: [String], scope: String, scopeTitle: String, tracker: String, reason: String? = nil,
                column: String? = nil, columns: [TrackerColumn] = [], suggestedColumn: String? = nil) {
        self.workItem = workItem
        self.title = title
        self.type = type
        self.event = event
        self.current = current
        self.suggested = suggested
        self.states = states
        self.tags = tags
        self.scope = scope
        self.scopeTitle = scopeTitle
        self.tracker = tracker
        self.reason = reason
        self.column = column.flatMap { $0.isEmpty ? nil : $0 }
        self.columns = columns
        self.suggestedColumn = suggestedColumn
    }

    enum CodingKeys: String, CodingKey {
        case workItem, title, type, event, current, suggested, states, tags, scope, scopeTitle, tracker, reason, column, columns, suggestedColumn
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        workItem = try c.decode(Int.self, forKey: .workItem)
        title = try c.decode(String.self, forKey: .title)
        type = try c.decode(String.self, forKey: .type)
        event = try c.decode(TrackerEvent.self, forKey: .event)
        current = try c.decode(String.self, forKey: .current)
        suggested = try c.decodeIfPresent(String.self, forKey: .suggested)
        states = try c.decode([TrackerState].self, forKey: .states)
        tags = try c.decode([String].self, forKey: .tags)
        scope = try c.decode(String.self, forKey: .scope)
        scopeTitle = try c.decode(String.self, forKey: .scopeTitle)
        tracker = try c.decode(String.self, forKey: .tracker)
        reason = try c.decodeIfPresent(String.self, forKey: .reason)
        column = try c.decodeIfPresent(String.self, forKey: .column)
        columns = try c.decodeIfPresent([TrackerColumn].self, forKey: .columns) ?? []
        suggestedColumn = try c.decodeIfPresent(String.self, forKey: .suggestedColumn)
    }

    /// The type's name in full: "Product Backlog Item" for a pbi.
    var typeName: String? {
        type.isEmpty ? nil : TrackerRules.typeKey(type) == "productbacklogitem" ? "Product Backlog Item" : type
    }

    /// "Implementation started on #4211 “Apple Pay in checkout” (Product Backlog Item, New in Azure DevOps, in the
    /// Active column). Move it on the board?"
    public var question: String {
        let item = "#\(workItem)" + (title.isEmpty ? "" : " “\(title)”")
        let details = [typeName, current.isEmpty ? nil : "\(current) in \(tracker)", column.map { "in the \($0) column" }].compactMap { $0 }
        return happened(item) + (details.isEmpty ? "" : " (" + details.joined(separator: ", ") + ")") + ". Move it on the board?"
    }

    private func happened(_ item: String) -> String {
        switch event {
        case .start: "Implementation started on \(item)"
        case .pr: "A pull request was made for \(item)"
        case .merged: "The pull request for \(item) was merged"
        }
    }

    /// The card's title: "Move #7311 on the board?"
    public var headline: String { "Move #\(workItem) on the board?" }

    /// What happened, for the card: "A pull request was made".
    public var happening: String {
        switch event {
        case .start: "Implementation started"
        case .pr: "A pull request was made"
        case .merged: "The pull request was merged"
        }
    }

    /// Where it is, in a quiet line: "Bug · In Progress · column Active · Azure DevOps".
    public var whereItIs: String {
        [type.isEmpty ? nil : TrackerRules.short(type), current.isEmpty ? nil : current, column.map { "column \($0)" }, tracker]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// The answer offered first: a column (with the state it keeps), else a state.
    public enum Primary: Equatable, Sendable {
        case column(String, keeps: String?)
        case state(String)

        /// "Move to In PR (stays In Progress)", "Move to Active", "Set to Resolved".
        public var title: String {
            switch self {
            case .column(let c, let keeps?): "Move to \(c) (stays \(keeps))"
            case .column(let c, nil): "Move to \(c)"
            case .state(let s): "Set to \(s)"
            }
        }
    }

    public var primary: Primary? {
        if let c = suggestedColumn {
            let keeps = columns.first { $0.name.caseInsensitiveCompare(c) == .orderedSame }?.state
            return .column(c, keeps: keeps.flatMap { $0.caseInsensitiveCompare(current) == .orderedSame ? $0 : nil })
        }
        return suggested.map(Primary.state)
    }

    /// What an answer does: move to a column, set a state, or leave the item as it is.
    public enum Choice: Equatable, Sendable {
        case column(String)
        case state(String)
        case leave
    }

    /// The ask as plain options, for a card that doesn't know `trackerAsk` (a factory board's wait, a Needs you
    /// question): the primary when there is one, else the type's next states (or the board's next columns when its
    /// states aren't known), then "Leave it".
    public var choices: [(title: String, choice: Choice)] {
        var out: [(title: String, choice: Choice)] = []
        switch primary {
        case let p?:
            switch p {
            case .column(let c, _): out.append((p.title, .column(c)))
            case .state(let s): out.append((p.title, .state(s)))
            }
        case nil:
            out += nextStates.map { ("Set to \($0)", .state($0)) }
            if out.isEmpty { out += nextColumns.map { ("Move to \($0.name)", .column($0.name)) } }
        }
        out.append(("Leave it", .leave))
        return out
    }

    public var options: [String] { choices.map(\.title) }

    /// The type's states after where it is now, Removed left out.
    public var nextStates: [String] {
        states.filter { $0.category != "Removed" && $0.name != "Removed" && TrackerRules.isForward($0.name, from: current, states: states) }
            .map(\.name)
    }

    /// The board's columns after the one it is in (all of them when that isn't known), that don't take it back a state.
    public var nextColumns: [TrackerColumn] {
        columns.filter { TrackerRules.isForwardColumn($0.name, from: column, state: current, columns: columns, states: states) }
    }

    /// What an answer in words means, given where a card without `trackerAsk` showed `options`: one of them (also
    /// a column or state named on its own, or "move to"/"set to" it), or with `words`, a clear yes (the primary, or the
    /// only move offered) or no (leave it). Nil when it doesn't answer the ask.
    public func choice(answering text: String, words: Bool = true) -> Choice? {
        let said = Self.normalized(text)
        guard !said.isEmpty else { return nil }
        if let hit = choices.first(where: { Self.normalized($0.title) == said }) { return hit.choice }
        var name = said
        for prefix in ["move it to the ", "move it to ", "move to the ", "move to ", "set it to ", "set to "] where name.hasPrefix(prefix) {
            name = String(name.dropFirst(prefix.count))
            if name.hasSuffix(" column") { name = String(name.dropLast(" column".count)) }
            break
        }
        if let c = columns.first(where: { Self.normalized($0.name) == name }) { return .column(c.name) }
        if let st = states.first(where: { Self.normalized($0.name) == name }) { return .state(st.name) }
        guard words else { return nil }
        switch Self.yesOrNo(text) {
        case true?:
            let moves = choices.filter { $0.choice != .leave }
            if primary != nil || moves.count == 1 { return moves.first?.choice }
            return nil
        case false?:
            return .leave
        case nil:
            return nil
        }
    }

    /// Lower case, single spaces, no punctuation around words: "Move to In PR (stays In Progress)." → "move to in pr
    /// (stays in progress)".
    static func normalized(_ text: String) -> String {
        let t = text.lowercased().replacingOccurrences(of: "’", with: "'")
        let words = t.split(whereSeparator: \.isWhitespace).map(String.init)
        return words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " .!?,;:\"'“”"))
    }

    private static let yesAnchors: Set<String> = ["yes", "y", "yeah", "yep", "yup", "ja", "jo", "jep", "jeps", "ok", "okay", "k", "sure",
                                                  "move", "do", "flyt", "gør", "alright", "fine", "correct", "go"]
    private static let yesFiller: Set<String> = ["it", "please", "thanks", "thank", "you", "ahead", "den", "det", "gerne", "tak",
                                                 "that", "the", "suggestion", "just", "right", "sounds", "good", "så", "bare"]
    private static let noAnchors: Set<String> = ["no", "n", "nope", "nah", "nej", "don't", "dont", "not", "leave", "skip", "keep",
                                                 "let", "lad", "ikke", "close", "dismiss"]
    private static let noFiller: Set<String> = ["it", "thanks", "thank", "you", "tak", "as", "is", "alone", "move", "do", "den", "det",
                                                "være", "vaere", "please", "for", "now", "just", "there", "where", "it's", "its", "be",
                                                "flyt", "stay", "the", "same", "that", "så", "bare", "nu", "hvor", "er"]

    /// Whether words clearly say yes (yes, ja, ok, sure, move it, do it…) or no (no, nej, leave it, don't…): every
    /// word one of those or a polite filler. Nil when they say anything else.
    public static func yesOrNo(_ text: String) -> Bool? {
        let words = text.lowercased().replacingOccurrences(of: "’", with: "'")
            .components(separatedBy: CharacterSet.letters.union(CharacterSet(charactersIn: "'")).inverted)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "'")) }.filter { !$0.isEmpty }
        guard !words.isEmpty, words.count <= 8 else { return nil }
        if words.contains(where: noAnchors.contains), words.allSatisfy({ noAnchors.contains($0) || noFiller.contains($0) }) { return false }
        if words.contains(where: yesAnchors.contains), words.allSatisfy({ yesAnchors.contains($0) || yesFiller.contains($0) }) { return true }
        return nil
    }

    /// The states "Another column or state…" offers: every one but where it is now.
    public var otherStates: [String] {
        states.map(\.name).filter { $0.caseInsensitiveCompare(current) != .orderedSame && $0 != "Removed" }
    }

    /// The columns it offers: every one but the one it is in.
    public var otherColumns: [TrackerColumn] {
        columns.filter { c in column.map { c.name.caseInsensitiveCompare($0) != .orderedSame } ?? true }
    }

    /// "Every time for PBIs in Shop", or with a tag "Every time for PBIs tagged hotfix in Shop".
    public func rememberTitle(tag: String?) -> String {
        "Every time for " + TrackerRule(event: event, scope: scope, type: type.isEmpty ? nil : type, tag: tag, action: .ask)
            .subject(scopeTitle: scopeTitle)
    }

    /// The rule an "every time" answer saves.
    public func rule(_ action: TrackerAction, tag: String?, now: Date = Date()) -> TrackerRule {
        TrackerRule(event: event, scope: scope, type: type.isEmpty ? nil : type, tag: tag, action: action, created: now)
    }

    /// The board moved on by itself: to the suggested column or state, or past it (any move forward when nothing
    /// was suggested). `column` is the item's column now, when known.
    public func settled(by state: String, column now: String? = nil) -> Bool {
        if let now, let at = TrackerRules.columnIndex(now, in: columns) {
            if let target = suggestedColumn, let t = TrackerRules.columnIndex(target, in: columns), at >= t { return true }
            if suggestedColumn == nil, suggested == nil, let was = column.flatMap({ TrackerRules.columnIndex($0, in: columns) }), at > was {
                return true
            }
        }
        if event == .pr, let now, TrackerRules.pastReview(column: now, state: state, columns: columns, states: states) { return true }
        guard !state.isEmpty, state.caseInsensitiveCompare(current) != .orderedSame else { return false }
        if states.isEmpty { return true }
        if let s = suggested {
            return state.caseInsensitiveCompare(s) == .orderedSame || TrackerRules.isForward(state, from: s, states: states)
        }
        return TrackerRules.isForward(state, from: current, states: states)
    }
}

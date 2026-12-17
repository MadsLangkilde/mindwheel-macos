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

/// How a rule moves an item: to a state, by asking the user, or not at all.
public enum TrackerAction: Equatable, Hashable, Sendable {
    case set(String)
    case ask
    case leave

    public var kind: String {
        switch self {
        case .set: "set"
        case .ask: "ask"
        case .leave: "leave"
        }
    }

    public var title: String {
        switch self {
        case .set(let s): "Move to \(s)"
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

    enum CodingKeys: String, CodingKey { case id, event, scope, type, tag, action, state, created }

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

    /// The rule as a sentence, in Markdown: "When **work starts** on a **Bug** in **Shop** → **Move to Active**".
    public func sentence(scopeTitle: String?) -> String {
        let item = type.map { "\(TrackerRules.article($0)) **\(TrackerRules.short($0))**" } ?? "**any item**"
        let tagged = tag.map { " tagged **\($0)**" } ?? ""
        let place = scope == nil ? "in **any project**" : "in **\(scopeTitle ?? scope!)**"
        return "When **\(event.title.lowercased())** \(event.preposition) \(item)\(tagged) \(place) → **\(action.title)**"
    }
}

/// What to do about an event on an item, once its rule and states are known.
public enum TrackerDecision: Equatable, Sendable {
    /// Move it there: forward, and a state its type has.
    case move(String)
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
    /// for a pull request; Resolved, else Done or Closed, once it is merged. Nil when the item is there or past it,
    /// or (for a pull request) when the type has no such state.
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
                candidates = states.filter { $0.category == "Resolved" }.map(\.name) + states.filter { $0.category == "Completed" }.map(\.name)
            }
        }
        return candidates.first { isForward($0, from: current, states: states) }
    }

    /// What to do about an event, given the rule that matched (nil: none did) and the item's states (empty when they
    /// aren't known). A rule never moves an item backwards, and one naming a state the type doesn't have asks.
    public static func decide(_ event: TrackerEvent, rule: TrackerRule?, current: String, states: [TrackerState],
                              type: String) -> TrackerDecision {
        switch rule?.action {
        case .leave?:
            return .leave
        case .set(let target)?:
            // Unknown states: the session that moves it is told to leave it where it is when it is there or past it.
            if states.isEmpty { return target.caseInsensitiveCompare(current) == .orderedSame ? .nothing : .move(target) }
            guard let canonical = states.first(where: { $0.name.caseInsensitiveCompare(target) == .orderedSame })?.name else {
                return .ask(reason: "Your rule says Move to \(target), but \(plural(type)) have no state \(target) here.")
            }
            return isForward(canonical, from: current, states: states) ? .move(canonical) : .nothing
        case .ask?, nil:
            if suggestion(event, current: current, states: states) != nil { return .ask(reason: nil) }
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

    public init(workItem: Int, title: String, type: String, event: TrackerEvent, current: String, suggested: String?,
                states: [TrackerState], tags: [String], scope: String, scopeTitle: String, tracker: String, reason: String? = nil) {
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
    }

    /// "Implementation started on #4211 “Apple Pay in checkout” (Product Backlog Item, New in Azure DevOps). Move it
    /// on the board?"
    public var question: String {
        let item = "#\(workItem)" + (title.isEmpty ? "" : " “\(title)”")
        let typeName = type.isEmpty ? nil : TrackerRules.typeKey(type) == "productbacklogitem" ? "Product Backlog Item" : type
        let details = [typeName, current.isEmpty ? nil : "\(current) in \(tracker)"].compactMap { $0 }
        let what = switch event {
        case .start: "Implementation started on \(item)"
        case .pr: "A pull request was made for \(item)"
        case .merged: "The pull request for \(item) was merged"
        }
        return what + (details.isEmpty ? "" : " (" + details.joined(separator: ", ") + ")") + ". Move it on the board?"
    }

    /// The states "Another state…" offers: every one but where it is now.
    public var otherStates: [String] {
        states.map(\.name).filter { $0.caseInsensitiveCompare(current) != .orderedSame && $0 != "Removed" }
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

    /// The board moved on by itself: to the suggested state or past it (any move forward when nothing was suggested).
    public func settled(by state: String) -> Bool {
        guard !state.isEmpty, state.caseInsensitiveCompare(current) != .orderedSame else { return false }
        if states.isEmpty { return true }
        if let s = suggested {
            return state.caseInsensitiveCompare(s) == .orderedSame || TrackerRules.isForward(state, from: s, states: states)
        }
        return TrackerRules.isForward(state, from: current, states: states)
    }
}

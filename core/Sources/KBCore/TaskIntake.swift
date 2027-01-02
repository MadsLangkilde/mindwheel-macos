import Foundation

/// Tasks handed over in one go (the phone's or the Mac's Add tasks form), made into work items one after another
/// while whoever handed them over moves on. Kept on disk until they are all made, so neither a dropped connection nor
/// quitting MindWheel loses one.
public struct TaskIntake: Codable, Equatable, Sendable, Identifiable {
    public struct Item: Codable, Equatable, Sendable {
        public enum State: String, Codable, Sendable { case waiting, making, created, failed }

        public var title: String
        public var state: State = .waiting
        public var number: Int?
        public var error: String?

        public init(title: String) { self.title = title }
    }

    /// The sender's own id for the hand-over: the same one again is the same tasks, never made twice.
    public var id: String
    public var scope: String
    public var kind: String
    public var description: String?
    public var sprint: String
    /// The factory to queue them in.
    public var factory: String?
    /// Start (or resume) the factory once the first one is made.
    public var start: Bool
    public var asked: Date
    public var finished: Date?
    public var items: [Item]

    public init(id: String, scope: String, titles: [String], kind: String = "pbi", description: String? = nil, sprint: String = "none",
                factory: String? = nil, start: Bool = false, asked: Date = Date()) {
        self.id = id
        self.scope = scope
        self.kind = kind
        self.description = description
        self.sprint = sprint
        self.factory = factory
        self.start = start
        self.asked = asked
        items = titles.map(Item.init(title:))
    }

    public static let maxTitles = 100
    public static let closedMidway = "MindWheel closed while making this one, so it may be in the tracker already. Check before you try again."

    /// Whether `id` may name a hand-over, and its file: letters, digits, `-` and `_`.
    public static func isValid(id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 64 && id.utf8.allSatisfy { c in
            (48...57).contains(c) || (65...90).contains(c) || (97...122).contains(c) || c == 45 || c == 95
        }
    }

    /// Still to be made, the one being made included.
    public var preparing: [Item] { items.filter { $0.state == .waiting || $0.state == .making } }
    public var created: [Item] { items.filter { $0.state == .created } }
    public var failed: [Item] { items.filter { $0.state == .failed } }
    public var isFinished: Bool { preparing.isEmpty }

    /// After MindWheel closed in the middle: the one being made may or may not be in the tracker, so it isn't made
    /// again by itself.
    public mutating func recover() {
        for i in items.indices where items[i].state == .making {
            items[i].state = .failed
            items[i].error = Self.closedMidway
        }
    }

    /// The failed ones are tried again. False when there are none.
    public mutating func retry() -> Bool {
        guard !failed.isEmpty else { return false }
        for i in items.indices where items[i].state == .failed {
            items[i].state = .waiting
            items[i].error = nil
        }
        finished = nil
        return true
    }

    static func count(_ n: Int) -> String { "\(n) task\(n == 1 ? "" : "s")" }

    /// The board's line while some are on their way; nil when none is.
    public static func preparingText(_ n: Int) -> String? {
        n == 0 ? nil : "\(count(n)) \(n == 1 ? "is" : "are") being prepared and will be added soon"
    }

    /// The answer to a hand-over.
    public static func acceptedText(_ n: Int) -> String { "Got \(count(n)). \(n == 1 ? "It's" : "They're") being prepared; you can carry on." }

    /// What came of it, once all are done.
    public func resultText(factory name: String?) -> String {
        var parts: [String] = []
        let made = created
        if !made.isEmpty {
            let numbers = made.compactMap(\.number).map { "#\($0)" }
            parts.append("Added \(Self.count(made.count))" + (name.map { " to \($0)" } ?? "")
                         + (numbers.isEmpty ? "" : " (\(numbers.joined(separator: ", ")))") + ".")
        }
        if let first = failed.first {
            parts.append("Couldn't add " + (failed.count == 1 ? "“\(first.title)”" : Self.count(failed.count)) + ": \(first.error ?? "it didn't work").")
        }
        return parts.joined(separator: " ")
    }
}

import Foundation

/// How much Claude may do on its own with the open review comments on one of the user's pull requests.
public enum PRCommentsMode: String, CaseIterable, Sendable, Identifiable {
    case withMe, simpleOnly, all

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .withMe: return "Go Through Them with Me"
        case .simpleOnly: return "Handle Simple Ones, Ask Me the Rest"
        case .all: return "Handle All Without Asking"
        }
    }

    public var systemImage: String {
        switch self {
        case .withMe: return "person.2"
        case .simpleOnly: return "wand.and.stars"
        case .all: return "bolt"
        }
    }

    public var help: String {
        switch self {
        case .withMe: return "One comment at a time. Nothing is changed, pushed, posted or resolved without your yes."
        case .simpleOnly: return "Clear-cut fixes and answers are done, pushed, replied to and resolved. Anything that needs your judgement is asked at the end."
        case .all: return "Every comment is fixed or answered, pushed and replied to. Disagreements get a reply and stay open for the reviewer."
        }
    }

    /// What the session shows as the user's message.
    public func display(_ pr: PullRequest) -> String {
        switch self {
        case .withMe: return "Go through the comments on !\(pr.id) with me"
        case .simpleOnly: return "Handle the simple comments on !\(pr.id), ask me about the rest"
        case .all: return "Handle all comments on !\(pr.id) without asking"
        }
    }

    public func prompt(_ pr: PullRequest) -> String {
        let intro = """
        Handle the open review comments on my pull request !\(pr.id) (“\(pr.title)”) in \(pr.repo), branch `\(pr.source)` into `\(pr.target)`: \(pr.url)
        Read them with `kb pr show \(pr.id)`. Work in the branch's worktree if there is one, else check the branch out. \
        Follow the repository's own rules for code, tests, commits and pushing. \
        When a session under you made this pull request (`kb crew status`), give it the changes, also when it isn't running; don't start a new one.
        Replies are posted as me: short and plain, saying what changed (with the commit) or why not. \
        Never mention Claude, sessions, agents or tools in a reply.
        """
        let body: String
        switch self {
        case .withMe:
            body = """
            Take the open threads one at a time: say what the reviewer asks, whether you agree and why, and propose a code fix or a reply. \
            Ask me with choices before you change code, commit, push, post a reply (`kb pr reply`) or resolve a thread (`kb pr thread --status fixed`).
            """
        case .simpleOnly:
            body = """
            First sort every open thread into simple or needs me, and show me the list in one short table.
            Simple: the reviewer's intent is clear and there is one obvious answer — a typo, a rename, a missing test or null check, \
            a small fix the reviewer spelled out, a question the code answers.
            Needs me: a change of behaviour, design or scope; anything you disagree with; an unclear ask; a product or UX decision; \
            anything risky or touching more than the lines commented on.
            For the simple ones you have my permission, without asking: fix them, run the relevant tests, commit, push to `\(pr.source)`, \
            then reply on each thread with what changed and resolve it (`kb pr reply \(pr.id) <thread> --text "…" --status fixed`).
            Then ask me about each needs-me thread with choices, one at a time, and act on my answer.
            End with a short summary: resolved, waiting for me, left open.
            """
        case .all:
            body = """
            You have my permission to handle every open thread without asking: fix what you agree with, run the relevant tests, \
            commit, push to `\(pr.source)`, reply on the thread with what changed and resolve it (`kb pr reply \(pr.id) <thread> --text "…" --status fixed`).
            Where you disagree or the ask is unclear, change nothing: reply with your reasoning or question and leave the thread open for the reviewer.
            Only stop and ask me if a fix would change behaviour a user sees, or tests fail in a way you cannot fix.
            End with a short summary: resolved, answered and left open, and anything I should look at.
            """
        }
        return intro + "\n\n" + body
    }
}

/// New comments on one of the user's pull requests since MindWheel last looked: more open threads, or newer comments
/// by others. The first look only sets the baseline.
public enum PRCommentWatch {
    public struct Baseline: Equatable, Sendable {
        public var openThreads: Int
        /// Others' newest comment (ISO 8601, so it sorts as text).
        public var latest: String

        public init(openThreads: Int, latest: String) {
            self.openThreads = openThreads
            self.latest = latest
        }
    }

    public struct News: Equatable, Sendable {
        public var newThreads: Int
        public var newComments: Int
        /// Who wrote the new comments, in order of first appearance.
        public var authors: [String]

        public init(newThreads: Int, newComments: Int, authors: [String]) {
            self.newThreads = newThreads
            self.newComments = newComments
            self.authors = authors
        }
    }

    public static func baseline(_ pr: PullRequest) -> Baseline {
        Baseline(openThreads: pr.openThreads, latest: (pr.othersComments ?? []).map(\.date).max() ?? "")
    }

    public static func news(_ pr: PullRequest, since was: Baseline) -> News? {
        let fresh = (pr.othersComments ?? []).filter { $0.date > was.latest }.sorted { $0.date < $1.date }
        let threads = max(0, pr.openThreads - was.openThreads)
        // Where `kb` says who commented, a thread the author opened themselves isn't news.
        guard pr.othersComments == nil ? threads > 0 : !fresh.isEmpty else { return nil }
        var authors: [String] = []
        for c in fresh where !c.author.isEmpty && !authors.contains(c.author) { authors.append(c.author) }
        return News(newThreads: threads, newComments: fresh.count, authors: authors)
    }

    /// "2 new comments from Dana on !4211", for a notification.
    public static func sentence(_ news: News, pr: Int) -> String {
        let count = max(news.newComments, news.newThreads)
        let what = news.newComments > 0 ? "new comment" : "new comment thread"
        var s = "\(count) \(what)\(count == 1 ? "" : "s")"
        if !news.authors.isEmpty { s += " from " + names(news.authors) }
        return s + " on !\(pr)"
    }

    static func names(_ list: [String]) -> String {
        let first = list.map { $0.split(separator: " ").first.map(String.init) ?? $0 }
        switch first.count {
        case 0: return ""
        case 1: return first[0]
        case 2: return "\(first[0]) and \(first[1])"
        default: return "\(first[0]), \(first[1]) and \(first.count - 2) more"
        }
    }

    public static let showFirst = "Show me the comments first"
    public static let later = "Later"

    /// The options the session asks with, in order.
    public static var options: [String] { PRCommentsMode.allCases.map(\.title) + [showFirst, later] }

    /// The handling mode an answer names, when it is one of the mode titles.
    public static func mode(answer: String) -> PRCommentsMode? {
        let a = ChoiceAnswer.label(answer.trimmingCharacters(in: .whitespacesAndNewlines)).trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return PRCommentsMode.allCases.first { $0.title.caseInsensitiveCompare(a) == .orderedSame }
    }

    /// The answer asks to see the comments before choosing; the session asks again after.
    public static func showsFirst(_ answer: String) -> Bool {
        ChoiceAnswer.label(answer.trimmingCharacters(in: .whitespacesAndNewlines)).caseInsensitiveCompare(showFirst) == .orderedSame
    }

    /// What the session is told: read the new comments, sum each up in a line, and ask how to answer.
    public static func prompt(_ pr: PullRequest, news: News) -> String {
        let meaning = PRCommentsMode.allCases.map { "- \($0.title): \($0.help)" }.joined(separator: "\n")
        return """
        \(sentence(news, pr: pr.id)) (“\(pr.title)”), and \(pr.openThreads) open thread\(pr.openThreads == 1 ? "" : "s") in all.
        Read them with `kb pr show \(pr.id)`. Then tell me, one line per open thread, who asks what (newest first), \
        and ask me how to answer as a choices question with exactly these options:
        \(options.map { "- " + $0 }.joined(separator: "\n"))
        What they mean:
        \(meaning)
        - \(showFirst): show each open thread in full (file, line, every comment), then ask again with the same options.
        - \(later): leave them; I'll come back to them.
        If I pick one of the first three, MindWheel sends you its full instructions next. If I answer in my own words, \
        do what I say, following the option it matches.
        Change nothing, commit nothing, and reply to or resolve nothing before I choose.
        """
    }
}

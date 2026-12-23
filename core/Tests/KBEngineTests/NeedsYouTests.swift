import Foundation
import KBCore
import Testing
@testable import KBEngine

/// "Needs you" means something to answer, the same item everywhere: the session's list entry, the factory board and
/// the overview, and answering it in one place clears it in all.
@MainActor
@Suite struct NeedsYouTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("kb-needs-\(UUID().uuidString)")
    let defaults = UserDefaults(suiteName: "kb-needs-\(UUID().uuidString)")!

    func write(_ path: String, _ text: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func makeEngine() throws -> MindWheelEngine {
        try write("kb.json", #"{"version": 1, "projects": [{"id": "alpha", "title": "Alpha", "paths": []}]}"#)
        try write("projects/alpha/facts/one.md", "---\ntitle: One\n---\nFirst.\n")
        defaults.set("Me", forKey: "myName")
        let platform = EnginePlatform(name: "Windows", machineWord: "PC", secrets: MemorySecretStore(), transport: FakeTransport(),
                                      defaults: defaults, pluginRoot: { "/nonexistent" })
        let engine = MindWheelEngine(rootPath: root.path, platform: platform, remoteFolder: root.appendingPathComponent("remote"))
        engine.isolate(in: root.appendingPathComponent("data"))
        engine.reload()
        return engine
    }

    /// A factory working on #7, with its task's session.
    func factory(_ engine: MindWheelEngine) throws -> (String, WorkSession) {
        engine.tracker.backlog = TrackerBacklog(me: "Me", items: [TrackerBacklog.Item(id: 7, title: "Do it", scope: "alpha", assignee: "Me", mine: true)])
        engine.tracker.backlogFetched = Date()
        var rules = FactoryRules()
        rules.scopes = ["alpha"]
        let id = engine.factories.save(id: nil, name: "Line", rules: rules)
        let i = try #require(engine.factories.list.firstIndex { $0.id == id })
        engine.factories.list[i].run = FactoryRun(endsAt: nil)
        engine.factories.lastTick = .distantPast
        engine.factories.tick()
        let task = try #require(engine.factories.factory(id)?.run?.tasks.first)
        return (id, try #require(engine.sessions.session(task.sessionID)))
    }

    func card(_ engine: MindWheelEngine, _ id: String) throws -> JSONValue {
        let board = engine.factories.boardJSON(try #require(engine.factories.factory(id)))
        let cards = board["lanes"]?.array?.flatMap { $0["cards"]?.array ?? [] } ?? []
        return try #require(cards.first { $0["workItem"]?.int == 7 })
    }

    @Test func aQuestionInPlainWordsShowsTheSameOptionsOnTheListAndTheBoard() throws {
        let engine = try makeEngine()
        let (id, s) = try factory(engine)
        s.chat.items.append(.init(role: .assistant, text: "Two ways work.\n\nWhich should I take?\n\n1. Patch it\n2. Rewrite it"))
        #expect(s.needsYou)
        let item = engine.sessionJSON(s)
        #expect(item["needsYou"]?.bool == true)
        #expect(item["question"]?["options"]?.array?.compactMap(\.string) == ["Patch it", "Rewrite it"])
        #expect(item["question"]?["ask"]?.string == "Which should I take?")
        #expect(item["waitsFor"]?.string == "Asks: Which should I take?")
        let c = try card(engine, id)
        #expect(c["lane"]?.string == "needsYou")
        #expect(c["waits"]?["options"]?.array?.compactMap(\.string) == ["Patch it", "Rewrite it"])
        #expect(c["state"]?.string == "needsYou")
    }

    @Test func aWorkingCardSaysSoAndShowsNoUnknownLanding() throws {
        let engine = try makeEngine()
        let (id, s) = try factory(engine)
        engine.factories.landings[s.id] = WorkLanding(state: .unknown, main: "main")
        var c = try card(engine, id)
        #expect(c["lane"]?.string == "working")
        #expect(c["landing"] == nil)
        engine.factories.landings[s.id] = WorkLanding(state: .local, branch: "wi/7", main: "main", unpushed: 1)
        #expect(try card(engine, id)["landing"] == nil)
        engine.factories.landings[s.id] = WorkLanding(state: .pullRequest, branch: "wi/7", main: "main",
                                                      pr: WorkPR(number: 3, state: .draft, head: "wi/7", base: "main"))
        c = try card(engine, id)
        #expect(c["landing"]?["state"]?.string == "pullRequest")
        #expect(["idle", "stopped", "working"].contains(c["state"]?.string ?? ""))
        #expect(c["stateText"]?.string?.isEmpty == false)
    }

    @Test func answeringInTheSessionClosesTheFactorysQuestion() throws {
        let engine = try makeEngine()
        let (id, s) = try factory(engine)
        engine.factories.asked(from: s.id, text: "Postgres or SQLite?", options: ["Postgres", "SQLite"], checkpoint: nil)
        #expect(engine.factories.factory(id)?.run?.openQuestions.count == 1)
        #expect(try card(engine, id)["waits"]?["kind"]?.string == "question")
        engine.sessions.send("SQLite", in: s)
        #expect(engine.factories.factory(id)?.run?.openQuestions.isEmpty == true)
        #expect(engine.factories.factory(id)?.run?.questions.first?.answer == "SQLite")
        #expect(try card(engine, id)["waits"] == nil)
    }

    @Test func aQuestionAboutFilingKnowledgeIsAskedApartAndDoesntHoldTheTask() throws {
        let engine = try makeEngine()
        let (id, s) = try factory(engine)
        s.chat.items.append(.init(role: .assistant, text: """
        It's in. Taking daily and shop out of that menu is a lasting product choice.

        **Record it as a decision?**

        ```choices
        Record it as a decision (Recommended)
        Don't record it
        ```
        """))
        #expect(s.needsYou)
        engine.factories.lastTick = .distantPast
        engine.factories.tick()
        let asked = engine.factories.factory(id)?.run?.openQuestions ?? []
        #expect(asked.count == 1)
        let q = try #require(asked.first)
        #expect(q.isKnowledgeAsk && q.workItem == 7 && q.text == "Record it as a decision?")
        #expect(q.options == ["Record it as a decision (Recommended)", "Don't record it"])
        #expect(!FactoryDecisions.holdsTask(q))
        let c = try card(engine, id)
        #expect(c["lane"]?.string != "needsYou")
        #expect(c["state"]?.string != "needsYou")
        #expect(c["waits"] == nil)
        // Listed among the things to answer, marked for the apps that show it apart.
        let listed = RemotePayloads.factory(try #require(engine.factories.factory(id)))["questions"]?.array ?? []
        #expect(listed.count == 1 && listed.first?["knowledge"]?.bool == true)

        engine.factories.lastTick = .distantPast
        engine.factories.tick()
        #expect(engine.factories.factory(id)?.run?.openQuestions.count == 1, "asked once")
        // The user writing about the work in the session doesn't settle it; an answer to it does.
        engine.factories.answeredInSession(s.id, "Also make the title a bit bigger")
        #expect(engine.factories.factory(id)?.run?.openQuestions.count == 1)
        engine.factories.answeredInSession(s.id, "Record it as a decision")
        #expect(engine.factories.factory(id)?.run?.openQuestions.isEmpty == true)
    }

    @Test func aQuestionAboutTheWorkStillWaitsForYou() throws {
        let engine = try makeEngine()
        let (id, s) = try factory(engine)
        s.chat.items.append(.init(role: .assistant, text: "**Merge #7 into `main` and push it?**\n\n```choices\nMerge into main and push (Recommended)\nLeave it for now\n```"))
        engine.factories.lastTick = .distantPast
        engine.factories.tick()
        #expect(engine.factories.factory(id)?.run?.openQuestions.isEmpty == true)
        #expect(try card(engine, id)["lane"]?.string == "needsYou")
    }

    @Test func aReplyThatEndsWithABareQuestionWaitsForAReplyButDoesntNeedYou() throws {
        let engine = try makeEngine()
        let s = engine.sessions.newSession(title: "Ask", show: false, space: .build)
        s.chat.items.append(.init(role: .assistant, text: "I tried both. Should the old one stay?"))
        let item = engine.sessionJSON(s)
        #expect(item["needsYou"]?.bool == false)
        #expect(item["question"] == nil)
        #expect(item["waitsForReply"]?.string == "Should the old one stay?")
    }

    @Test func aBackgroundSessionListedAsBlockedWithNothingToAnswerIsntNeedsYou() throws {
        let engine = try makeEngine()
        let s = engine.sessions.newSession(title: "Helper", show: false, space: .build)
        s.background = BackgroundRun(id: "abc", name: "helper")
        s.backgroundState = .blocked
        #expect(!s.needsYou && s.crewState == .idle)
        #expect(engine.sessionJSON(s)["needsYou"]?.bool == false)
        s.backgroundPrompt = BackgroundPrompt(title: "Allow Bash?", detail: "", options: ["Yes", "No"], selected: 0)
        #expect(s.needsYou)
    }
}

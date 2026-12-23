import KBCore
import KBEngine
import SwiftUI

struct FactoryEditRequest: Identifiable {
    let id = UUID()
    /// Nil for a new factory.
    var factoryID: String?
}

/// The software factories run in the engine (`FactoryLoop`); these are what the views call, and which factory
/// Build shows.
extension AppModel {
    static let factoryTag = "factory:"

    var factories: [Factory] { engine.factories.list }

    var factoryAsides: [UUID: ClaudeChat] { engine.factories.asides }

    func loadFactoriesIfNeeded() { engine.factories.loadIfNeeded() }

    func saveFactories() { engine.factories.save() }

    func factory(_ id: String?) -> Factory? { engine.factories.factory(id) }

    var selectedFactoryID: String? {
        guard let raw = buildSelection, raw.hasPrefix(Self.factoryTag) else { return nil }
        return String(raw.dropFirst(Self.factoryTag.count))
    }

    /// A new session about the factory, beside it, kept under the factory in Build's list once something is written.
    func askAboutFactory(_ id: String) {
        let s = engine.factories.newSession(about: id)
        let tag = Self.factoryTag + id
        if let pane = buildLayout.pane(showing: tag) {
            buildLayout.drop(s.id, on: pane.id, .trailing)
        } else {
            buildLayout.picked(tag) { _ in }
            buildLayout.drop(s.id, on: buildLayout.active, .trailing)
        }
        buildSelection = s.id
    }

    func showFactory(_ id: String?) {
        mode = .build
        buildSelection = Self.factoryTag + (id ?? scopeFactories.first?.id ?? "")
    }

    /// The factories that work in the chosen project or scope (every one for All).
    var scopeFactories: [Factory] { engine.factories.relevant(engine.scopeFilter(projectID)) }

    /// The sessions the user started about a factory that are in the chosen scope.
    func factorySessions(_ f: Factory) -> [WorkSession] {
        engine.factories.sessions(about: f.id).filter(engine.sessions.inChosenScope)
    }

    /// Questions waiting on the user, across the chosen scope's factories.
    var factoryQuestionCount: Int { engine.factories.questionCount(engine.scopeFilter(projectID)) }

    // MARK: Setting up

    @discardableResult
    func saveFactory(id: String?, name: String, rules: FactoryRules) -> String { engine.factories.save(id: id, name: name, rules: rules) }

    func renameFactory(_ id: String, _ name: String) { engine.factories.rename(id, name) }

    func editFactoryDashboard(_ id: String, _ edit: (inout FactoryDashboard) -> Void) { engine.factories.editDashboard(id, edit) }

    /// Fetches a work item's description and criteria once, for the context of a question about it.
    func loadWorkItemDetail(_ id: Int, scope: String) {
        guard workItemDetails[id] == nil, !workItemDetailLoading.contains(id) else { return }
        workItemDetailLoading.insert(id)
        let cli = cli
        Task {
            if let out = try? await cli.run(["tracker", "item", String(id), "--json", "--scope", scope]),
               let detail = try? WorkItemDetail.decode(out) {
                workItemDetails[id] = detail
            }
            workItemDetailLoading.remove(id)
        }
    }

    func deleteFactory(_ id: String) { engine.factories.delete(id) }

    var factoryScopes: [KBProject] { engine.factories.scopes }

    var overviewScopeID: String? { engine.factories.overviewScopeID }

    // MARK: Running

    func startFactory(_ id: String) { engine.factories.start(id) }

    func stopFactory(_ id: String, reason: String = "You stopped it.") { engine.factories.stop(id, reason: reason) }

    func pauseFactory(_ id: String) { engine.factories.pause(id) }

    func resumeFactory(_ id: String) { engine.factories.resume(id) }

    func skipFactoryItem(_ id: String, _ item: Int) { engine.factories.skipItem(id, item) }

    /// Puts work items back in Up next to start again from scratch, and says what that did in the notice bar.
    func requeueFactoryItems(_ id: String, _ items: [Int]) {
        guard !items.isEmpty, let name = engine.factories.factory(id)?.name else { return }
        Task {
            let r = await engine.factories.requeue(id, items: items, note: nil, keepWork: false)
            let run = engine.factories.factory(id)?.run
            engine.report(FactoryRequeueText.reply(r, factory: name, state: run?.status, paused: run?.isPaused == true))
        }
    }

    /// Makes the tasks in the tracker, queues them in `factory` when given, and says what happened in the notice bar.
    func createTasks(project: String?, titles: [String], bug: Bool, description: String?, factory: String?, start: Bool) {
        guard let scope = project ?? projectID, !titles.isEmpty else { return }
        engine.report("Creating \(titles.count == 1 ? "“\(titles[0])”" : "\(titles.count) tasks")…")
        Task {
            let r = await engine.createQuickWork(scope: scope, titles: titles, kind: bug ? "bug" : "pbi", description: description,
                                                 sprint: factory == nil ? "none" : "current", factory: factory, start: start)
            engine.report(r.text, error: r.created.isEmpty)
        }
    }

    /// Answers the factory's request to review a work item's pull request, and says what happened in the notice bar.
    func reviewFactoryItem(_ id: String, _ item: Int, _ decision: String, note: String? = nil) {
        engine.report(decision == "approve" ? "Approving #\(item)…" : decision == "claude" ? "Starting a review of #\(item)…" : "Telling #\(item)…")
        var params: [String: JSONValue] = ["factory": .string(id), "work_item": .number(Double(item)), "decision": .string(decision)]
        if let note { params["note"] = .string(note) }
        Task {
            switch await engine.actions.run("factory.review", .object(params), channel: .ui) {
            case .done(let r): engine.report(r.speech)
            case .failed(let why): engine.report(why, error: true)
            case .confirm: break
            }
        }
    }

    /// Moves a card to Done by hand, when its code is merged already or it needs nothing more.
    func finishFactoryItem(_ id: String, _ item: Int) {
        Task {
            switch await engine.actions.run("factory.item.done", ["factory": .string(id), "work_item": .number(Double(item))], channel: .ui) {
            case .done(let r): engine.report(r.speech)
            case .failed(let why): engine.report(why, error: true)
            case .confirm: break
            }
        }
    }

    func queueFactoryItems(_ id: String, _ items: [Int], remove: Bool = false) {
        guard let name = engine.factories.factory(id)?.name else { return }
        let list = ActionText.list(items.map { "#\($0)" })
        if remove {
            engine.factories.unqueue(id, items)
            engine.report("Took \(list) out of \(name)'s queue.")
        } else {
            engine.factories.queue(id, items)
            engine.report("Queued \(list) first in \(name).")
        }
    }

    func occupiesSlot(_ t: FactoryTask, in f: Factory) -> Bool { engine.factories.occupiesSlot(t, in: f) }

    func nextItems(_ f: Factory, backlog: TrackerBacklog) -> [TrackerBacklog.Item] { engine.factories.nextItems(f, backlog: backlog) }

    func factFingerprints(_ rules: FactoryRules) -> [String: String] { engine.factories.factFingerprints(rules) }

    func factoryProposals(_ f: Factory) -> [KBEntry] { engine.factories.proposals(f) }

    // MARK: Questions

    func answerFactoryQuestion(_ fid: String, _ qid: UUID, answer: String) { engine.factories.answer(fid, qid, answer: answer) }

    func allOpenQuestions() -> [FactoryQuestion] { engine.factories.allOpenQuestions() }

    func dismissAnsweredForYou(_ fid: String, _ qid: UUID) { engine.factories.dismissAnsweredForYou(fid, qid) }

    func addToAnsweredForYou(_ fid: String, _ qid: UUID, _ text: String) { engine.factories.addToAnsweredForYou(fid, qid, text) }

    func skipFactoryQuestion(_ fid: String, _ qid: UUID) { engine.factories.skipQuestion(fid, qid) }

    /// One prompt to Claude, never saved; nil when it fails or takes longer than `timeout`.
    func claudeOnce(_ prompt: String, system: String, model: String = "sonnet", tools: [String] = [],
                    timeout: TimeInterval = 120) async -> String? {
        await engine.claudeOnce(prompt, system: system, model: model, tools: tools, timeout: timeout)
    }

    // MARK: Side conversations on questions

    static let asideTools = FactoryLoop.asideTools

    func canStartAside(_ q: FactoryQuestion) -> Bool { engine.factories.canStartAside(q) }

    func startFactoryAside(_ q: FactoryQuestion) { engine.factories.startAside(q) }

    func askFactoryAside(_ qid: UUID, _ text: String) { engine.factories.askAside(qid, text) }

    func endFactoryAside(_ qid: UUID) { engine.factories.endAside(qid) }
}

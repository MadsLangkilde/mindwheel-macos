import Foundation
import KBCore

/// Questions that stop waiting on the user on their own (`StaleQuestion`): a session's question once its work is
/// done, and a session's or a factory's question once what its crew said since answers or replaces it, as Claude
/// judges. Whatever settles shows in the session as a note, and in the factory's log.
extension SessionHub {
    /// The question `s` waits on the user with, when that is all it waits for.
    func waitingQuestion(_ s: WorkSession) -> ClaudeChat.Item? {
        guard s.role != .overseer, s.background == nil, s.overviewAsk == nil, !s.archiveAsk, s.trustAsk == nil,
              !s.chat.isBusy, s.chat.denials.isEmpty, !sessionArchived(s) else { return nil }
        return s.openQuestion
    }

    /// Why `s`'s work is over: its factory task finished, or its work item or pull request is done.
    func workOver(_ s: WorkSession) -> String? {
        if let (_, t) = engine.factories.task(forSession: s.id), !t.isActive { return "#\(t.workItem) is done" }
        if s.space == .build, status(s) == .done { return doneReason(s) }
        return nil
    }

    func settleStaleQuestions() {
        guard backgroundChecks, Date().timeIntervalSince(staleTicked) > 8 * engine.calmFactor else { return }
        staleTicked = Date()
        for s in list {
            guard let q = waitingQuestion(s), let why = workOver(s) else { continue }
            settleOnItsOwn(s, q, because: why)
        }
        guard engine.claudeExecutable != nil else { return }
        for s in list where staleChecks < Self.staleChecksAtOnce {
            guard let q = waitingQuestion(s), let at = q.at else { continue }
            // What Claude itself said since counts too: it may have gone on by itself and settled it.
            check(s, question: q.text, asked: at, ownLater: true, settle: { [weak self] why in
                guard let self, self.waitingQuestion(s)?.id == q.id else { return }
                self.settleOnItsOwn(s, q, because: why)
            })
        }
        for f in engine.factories.list {
            for q in f.run?.openQuestions ?? [] where staleChecks < Self.staleChecksAtOnce {
                guard let s = session(q.sessionID) else { continue }
                check(s, question: q.text, asked: q.asked, ownLater: true, settle: { [weak self] why in
                    self?.engine.factories.closeQuestion(f.id, q.id, because: why, tellSession: true)
                })
            }
        }
    }

    static let staleChecksAtOnce = 3

    /// Asks Claude about a question once for each new thing said in its crew since; true when it asked.
    @discardableResult
    private func check(_ s: WorkSession, question: String, asked: Date, ownLater: Bool = false,
                       settle: @escaping @MainActor (String) -> Void) -> Bool {
        let later = laterInCrew(s, after: asked, own: ownLater)
        guard let last = later.last else { return false }
        let key = "\(s.id)|\(asked.timeIntervalSince1970)|\(last.at.timeIntervalSince1970)"
        guard staleChecked.insert(key).inserted else { return false }
        staleChecks += 1
        let prompt = StaleQuestion.prompt(session: s.title, question: question, later: later.map(\.said))
        Task { @MainActor [weak self] in
            let reply = await self?.engine.claudeOnce(prompt, system: StaleQuestion.system)
            guard let self else { return }
            self.staleChecks -= 1
            guard let reply, let v = StaleQuestion.parse(reply), !v.stillOpen else { return }
            settle(v.because)
        }
        return true
    }

    /// What the lead and members (and `own`: the session itself) said after `date`, oldest first; MindWheel's notes
    /// left out.
    private func laterInCrew(_ s: WorkSession, after date: Date, own: Bool) -> [(at: Date, said: StaleQuestion.Later)] {
        var crew = members(of: s)
        if s.role == .member, let lead = s.parentID.flatMap(session) { crew += [lead] + members(of: lead).filter { $0 !== s } }
        if own { crew.append(s) }
        // Sessions on the same work, and the ones the user talks to about its factory, can move it on too.
        let factoryAbout = engine.factories.task(forSession: s.id).map { FactoryLoop.about($0.factory.id) }
        for other in list where other !== s && !crew.contains(where: { $0 === other }) && other.role != .overseer {
            if let a = s.about, !a.isEmpty, other.about == a { crew.append(other) } else if let fa = factoryAbout, other.about == fa { crew.append(other) }
        }
        var out: [(Date, StaleQuestion.Later)] = []
        for c in crew {
            for item in c.chat.items {
                guard let at = item.at, at > date else { continue }
                switch item.role {
                case .assistant:
                    out.append((at, .init(who: c === s ? "\(c.title) (the asking session)" : c.title, text: item.text)))
                case .user:
                    let kind = StaleQuestion.kind(userMessage: item.text, from: item.from)
                    guard kind != .fromApp else { continue }
                    let body = CrewMessage.split(item.text)?.text ?? item.text
                    let who = kind == .fromUser ? "The user, in \(c.title)" : "\(item.from ?? CrewMessage.split(item.text)?.from ?? "A session") to \(c.title)"
                    out.append((at, .init(who: who, text: body)))
                default:
                    continue
                }
            }
        }
        return out.sorted { $0.0 < $1.0 }.map { (at: $0.0, said: $0.1) }
    }

    func settleOnItsOwn(_ s: WorkSession, _ q: ClaudeChat.Item, because: String) {
        s.questionSettledAt = max(Date(), q.at ?? Date())
        s.chat.note(StaleQuestion.note(because))
        save()
        crewChanged()
        remoteChanged(s)
    }
}

extension FactoryLoop {
    /// Closes factory questions that no longer wait on the user: their task finished, their session is gone, or the
    /// session went on after hearing from the user (or, for a member, its lead).
    func closeStaleQuestions(_ run: inout FactoryRun) -> [UUID] {
        var closed: [UUID] = []
        for i in run.questions.indices where run.questions[i].isOpen {
            let q = run.questions[i]
            let s = sessions.session(q.sessionID)
            let task = run.tasks.last { $0.sessionID == q.sessionID }
                ?? s?.parentID.flatMap { lead in run.tasks.last { $0.sessionID == lead } }
                ?? q.workItem.flatMap { w in run.tasks.last { $0.workItem == w } }
            // A question about filing knowledge waits for the user whatever the work does, until its session is gone.
            if q.isKnowledgeAsk {
                guard s == nil else { continue }
            }
            // The factory's own question about merged work isn't one the session moves on from.
            let moved = !q.asksAboutMerged && s.map { s in
                StaleQuestion.movedOn(after: q.asked, Self.messages(s), sessionsAnswer: s.role == .member)
            } ?? false
            guard let why = StaleQuestion.factoryReason(taskActive: task?.isActive ?? false,
                                                        sessionGone: s.map(sessions.isArchived) ?? true, movedOn: moved) else { continue }
            run.questions[i].answer = StaleQuestion.factoryAnswer
            run.questions[i].answered = Date()
            run.questions[i].coveredBy = why
            run.log("#\(q.workItem.map(String.init) ?? "–")'s question “\(q.text)” no longer needs you: \(why).", kind: .answer, workItem: q.workItem)
            closed.append(q.id)
        }
        return closed
    }

    static func messages(_ s: WorkSession) -> [StaleQuestion.Message] {
        s.chat.items.compactMap { item in
            guard let at = item.at else { return nil }
            switch item.role {
            case .assistant: return .init(.reply, at: at)
            case .user: return .init(StaleQuestion.kind(userMessage: item.text, from: item.from), at: at)
            default: return nil
            }
        }
    }

    /// Closes a question that no longer needs the user; `tellSession` tells the session that asked why.
    public func closeQuestion(_ fid: String, _ qid: UUID, because: String, tellSession: Bool) {
        guard let q = factory(fid)?.run?.questions.first(where: { $0.id == qid }), q.isOpen else { return }
        endAside(qid)
        if tellSession, let s = sessions.session(q.sessionID) {
            sessions.deliver("Your question “\(q.text)” no longer needs the user (\(because)). Go on with that; ask again only with what is still open.",
                             to: s, from: "the factory")
        }
        change(fid) { f in
            guard let i = f.run?.questions.firstIndex(where: { $0.id == qid }) else { return }
            f.run?.questions[i].answer = StaleQuestion.factoryAnswer
            f.run?.questions[i].answered = Date()
            f.run?.questions[i].coveredBy = because
            f.run?.log("#\(q.workItem.map(String.init) ?? "–")'s question “\(q.text)” no longer needs you: \(because).", kind: .answer, workItem: q.workItem)
        }
    }
}

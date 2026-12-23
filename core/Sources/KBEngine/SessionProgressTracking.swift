import Foundation
import KBCore

/// Keeps each working session's `progress` current: after it has said something new, at most every two minutes per
/// session and one look at a time, Claude reads the task, the skill's procedure and the latest of the conversation.
extension SessionHub {
    /// Each look runs Claude, so not too often, and less while MindWheel calms down.
    static let progressInterval: TimeInterval = 120

    /// The session whose progress to look at next: the one that has gone longest without a look.
    func progressCandidate(now: Date = Date()) -> WorkSession? {
        list.filter { s in
            s.background == nil && s.role != .overseer
                && now.timeIntervalSince(s.updated) < 1_800
                && s.chat.items.count > s.progressSeen
                && now.timeIntervalSince(s.progressAt) > Self.progressInterval * engine.calmFactor
                && s.chat.items.lazy.filter { $0.role == .assistant }.prefix(2).count >= 2
                && (s.chat.isBusy || s.progress == nil || s.progress?.done == false)
                && !s.isEmptyDraft && !sessionArchived(s)
                && s.chat.items.lazy.filter { $0.role == .assistant }.prefix(2).count == 2
        }.min { $0.progressAt < $1.progressAt }
    }

    func followProgress() {
        guard backgroundChecks, !progressChecking, engine.claudeExecutable != nil, let s = progressCandidate() else { return }
        progressChecking = true
        s.progressSeen = s.chat.items.count
        s.progressAt = Date()
        let items = s.chat.items
        let task = items.first { $0.role == .user }?.text ?? s.title
        let said = items.filter { $0.role == .assistant || $0.role == .user }.suffix(10).map {
            SessionProgress.Said(who: $0.role == .assistant ? "Claude" : ($0.from ?? "The user"), text: $0.text)
        }
        let busy = s.chat.isBusy
        let previous = s.progress
        let skill = SessionProgress.skillName(task)
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.progressChecking = false }
            var outline: String?
            if let skill {
                let catalog = await engine.skillCatalog(scope: s.project, session: s)
                let name = skill.split(separator: ":").last.map(String.init) ?? skill
                if let path = (catalog.first { $0.command == "/" + skill } ?? catalog.first { $0.name == name })?.path,
                   let text = try? String(contentsOfFile: path, encoding: .utf8) {
                    outline = SessionProgress.outline(skill: text)
                }
            }
            let prompt = SessionProgress.prompt(task: task, skill: skill, outline: outline, said: Array(said),
                                                previous: previous, busy: busy)
            guard let reply = await engine.claudeOnce(prompt, system: SessionProgress.system, model: "haiku", timeout: 90),
                  let p = SessionProgress.parse(reply), p != s.progress else { return }
            s.progress = p
            remoteChanged(s)
        }
    }
}

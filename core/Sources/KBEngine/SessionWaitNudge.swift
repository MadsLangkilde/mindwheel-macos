import Foundation
import KBCore

/// Sessions that ended their turn waiting for a command, test run or build to finish, with nothing left to wake them
/// (`BackgroundWait`): after a minute the engine asks them to check the result and carry on.
extension SessionHub {
    /// On the crew tick: nudges each quiet session whose last reply, since this hub started, waits for a run. Once
    /// per reply, at most `BackgroundWait.maxNudges` times until the user writes, each later than the one before.
    func nudgeWaitingSessions(now: Date = Date()) {
        guard backgroundChecks, loaded, engine.usage.limit == nil, !engine.claudeSignIn.isNeeded else { return }
        for s in list where s.background == nil && s.role != .overseer && !s.held && !s.limitStopped
            && s.connectionLostAt == nil && s.queued.isEmpty && s.inbox.isEmpty {
            guard let last = s.chat.items.last(where: { $0.role == .assistant || $0.role == .user }), last.role == .assistant,
                  last.id != s.backgroundNudged, let at = last.at, at >= startedAt,
                  BackgroundWait.shouldNudge(reply: last.text, repliedAt: at, now: now, busy: s.chat.isBusy,
                                             needsUser: s.crewState.needsUser, backgroundTasks: s.chat.backgroundTasks,
                                             nudges: s.backgroundNudges),
                  !sessionArchived(s) else { continue }
            s.backgroundNudged = last.id
            s.backgroundNudges += 1
            sendQuietly(BackgroundWait.nudge, note: BackgroundWait.status, in: s)
        }
    }
}

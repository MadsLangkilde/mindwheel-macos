import Foundation
import KBCore

/// Sessions whose turn failed because Claude couldn't be reached: their error offers Try Again, which carries them on
/// with whatever waited meanwhile.
extension SessionHub {
    func noteConnection(_ s: WorkSession, failed: Bool) {
        guard failed else {
            s.connectionLostAt = nil
            return
        }
        guard !s.limitStopped, s.connectionLostAt == nil, ConnectionDrop.matches(s.chat.lastError) else { return }
        s.connectionLostAt = Date()
    }

    /// Carries on now: its last message again when that is what failed, otherwise a note to carry on.
    public func resumeAfterDrop(_ s: WorkSession) {
        s.connectionLostAt = nil
        if s.chat.retryItemID != nil {
            retryLast(in: s)
        } else {
            send(ConnectionDrop.carryOn, in: s, display: ConnectionDrop.display, from: ChatSender.app)
        }
        save()
        crewChanged()
        remoteChanged(s)
    }
}

import Foundation
import KBCore

/// Sessions whose folder was deleted outside MindWheel. A session under a lead is archived and its lead told; any other
/// session counts as done, so it asks to be archived with that as the reason. Nothing is deleted, and archiving can be
/// undone.
extension SessionHub {
    func noteGoneFolders(now: Date = Date(), exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) {
        guard now.timeIntervalSince(goneChecked) > 20 else { return }
        goneChecked = now
        var archivedUnder: [String: [WorkSession]] = [:]
        for s in buildSessions where s.role != .overseer && s.archived != true && !s.chat.isRunning
            && (s.background == nil || s.backgroundState == .stopped) {
            let gone = FolderGone.isGone(s.workingDirectory, exists: exists)
            if gone != s.folderGone {
                s.folderGone = gone
                remoteChanged(s)
                crewChanged()
            }
            guard gone, s.role == .member, let lead = s.parentID else { continue }
            setArchived(s, true)
            archivedUnder[lead, default: []].append(s)
        }
        for (leadID, gone) in archivedUnder {
            engine.report("\(gone.map { "“\($0.title)”" }.joined(separator: ", ")): \(gone.count == 1 ? "its folder was" : "their folders were") deleted, so \(gone.count == 1 ? "it is" : "they are") archived.")
            guard let lead = session(leadID), !isArchived(lead) else { continue }
            deliverNote(FolderGone.leadNote(gone.map(\.title)), to: lead)
        }
    }
}

import Foundation
import KBCore
import KBEngine

/// The engine's `AppUpdating` on the Mac: the app's own `UpdateChecker`, so an update a phone starts shows in the
/// same sheet, with the same progress, as one started from MindWheel → Check for Updates….
@MainActor
final class MacAppUpdater: AppUpdating {
    private weak var model: AppModel?
    /// What the last check found, for the install that follows it.
    private var found: UpdateOffer?

    init(model: AppModel) { self.model = model }

    nonisolated var runningVersion: String? { UpdateChecker.runningVersion }

    func checkForUpdate() async throws -> AppUpdateCheck {
        guard let updates = model?.updates else { throw RemoteError(code: "failed", message: "MindWheel is closing.") }
        switch await UpdateChecker.check() {
        case .success(let offer):
            found = offer
            let why = updates.cannotInstall(offer)
            return AppUpdateCheck(running: UpdateChecker.runningVersion, latest: offer?.newest, canInstall: why == nil, reason: why)
        case .failure(let failure):
            throw RemoteError(code: "failed", message: failure.message)
        }
    }

    func installUpdate(version: String, progress: @escaping @MainActor (AppUpdateProgress) -> Void) {
        guard let model else { return }
        let updates = model.updates
        guard let offer = found, AppVersion(offer.newest.version) == AppVersion(version) else {
            return progress(AppUpdateProgress(version: version, phase: .failed, message: "Check for updates again first."))
        }
        if let why = updates.cannotInstall(offer) {
            return progress(AppUpdateProgress(version: version, phase: .failed, message: why))
        }
        if let why = unsavedChanges(model) {
            return progress(AppUpdateProgress(version: version, phase: .failed, message: why))
        }
        // The Mac shows it as its own: the sheet with the download's progress.
        updates.offer = offer
        model.notice = "A phone is updating MindWheel to \(version). It restarts by itself when it's done."
        updates.install(offer, progress: progress) { [weak model] in
            guard let model else { return nil }
            if let why = self.unsavedChanges(model) { return why }
            // The restarting event goes out to the phones first.
            try? await Task.sleep(for: .milliseconds(800))
            await model.restart(askFirst: false)
            return nil
        }
    }

    /// Quitting would ask on the Mac whether to save an entry: a phone's update doesn't go ahead then.
    private func unsavedChanges(_ model: AppModel) -> String? {
        guard model.hasUnsavedChanges else { return nil }
        return "“\(model.document?.title ?? "An entry")” has unsaved changes on the Mac. Save or close it there, then update again."
    }
}

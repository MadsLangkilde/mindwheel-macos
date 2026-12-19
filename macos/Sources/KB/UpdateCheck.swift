import AppKit
import KBCore
import KBEngine
import Observation
import SwiftUI

/// Asks software.guldfisklabs.com (or the team's own feed, Settings → About) whether a newer MindWheel is out: once a few seconds after
/// launch, quietly and never about a version the user skipped, and whenever they pick MindWheel → Check for Updates….
@MainActor
@Observable
final class UpdateChecker {
    static let skippedVersionKey = "updateSkippedVersion"
    static let platform = "macos"

    /// A newer release; the update popup shows while it is set.
    var offer: UpdateOffer?
    /// What Check for Updates… found when there was nothing to offer.
    var result: UpdateCheckResult?
    private(set) var isChecking = false
    /// While the offered DMG downloads: how far it is (0–1), nil before the size is known.
    private(set) var downloading: Double??
    /// Why the download didn't work, shown in the update sheet.
    var downloadError: String?
    /// After the download, while the new app is unpacked and checked.
    private(set) var preparing = false
    @ObservationIgnored private var downloadTask: Task<Void, Never>?
    /// Where an install started here (the sheet) reports its steps: the engine, which tells the phones.
    @ObservationIgnored var onProgress: ((AppUpdateProgress) -> Void)?
    /// The running install's reporter and version, until it restarts or fails.
    @ObservationIgnored private var reporting: (version: String, report: (AppUpdateProgress) -> Void)?
    /// Versions whose signature didn't check out, with why: not offered as installable again.
    @ObservationIgnored private(set) var refused: [String: String] = [:]
    @ObservationIgnored private var launchCheckStarted = false
    /// No cookies or cache kept between checks.
    nonisolated private static let session = URLSession(configuration: .ephemeral)

    nonisolated static var runningVersion: String? {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    func checkAtLaunch() {
        guard !launchCheckStarted else { return }
        launchCheckStarted = true
        cleanUpLeftovers()
        Task {
            try? await Task.sleep(for: .seconds(5))
            guard case .success(let found?) = await Self.check(), offer == nil,
                  !found.isSkipped(UserDefaults.standard.string(forKey: Self.skippedVersionKey)) else { return }
            offer = found
        }
    }

    /// From the menu: shows the offer even for a skipped version, and otherwise says it's the newest or why it failed.
    func checkNow() {
        guard !isChecking else { return }
        isChecking = true
        Task {
            let outcome = await Self.check()
            isChecking = false
            switch outcome {
            case .success(let found?): offer = found
            case .success(nil): result = .upToDate(Self.runningVersion ?? "")
            case .failure(let failure): result = .failed(failure.message)
            }
        }
    }

    /// With a checksum in the feed: downloads the DMG to Downloads, checks it and opens it. Without one: the browser.
    func download(_ offer: UpdateOffer) {
        guard let url = offer.downloadURL, let sha256 = offer.sha256 else {
            NSWorkspace.shared.open(offer.downloadURL ?? UpdateCheck.productPage)
            self.offer = nil
            return
        }
        downloadError = nil
        downloading = .some(nil)
        downloadTask = Task {
            let outcome = await Self.fetch(url, sha256: sha256, name: offer.fileName) { fraction in
                Task { @MainActor [weak self] in if self?.downloading != nil { self?.downloading = .some(fraction) } }
            }
            downloading = nil
            switch outcome {
            case .success(let file):
                NSWorkspace.shared.open(file)
                self.offer = nil
            case .failure(let why):
                if !Task.isCancelled, !why.message.isEmpty { downloadError = why.message }
            }
        }
    }

    /// Why this copy can't update itself in place (it runs from the disk image, or its folder is read-only); nil when it can.
    var cannotUpdateInPlace: String? {
        let app = Bundle.main.bundleURL
        return AppUpdate.cannotReplace(appPath: app.path,
                                       folderWritable: FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path))
    }

    /// Downloads and checks the DMG, puts its app beside this one and checks that too, then quits; once MindWheel has
    /// gone, the new app takes this one's place and opens. Each step goes to `progress` (a phone's install) or else
    /// `onProgress`. `restart` quits (asking first when sessions are working) and returns only when the quit was
    /// called off, with why when it knows.
    func install(_ offer: UpdateOffer, progress: ((AppUpdateProgress) -> Void)? = nil,
                 restart: @escaping @MainActor () async -> String?) {
        guard let url = offer.downloadURL, let sha256 = offer.sha256, cannotUpdateInPlace == nil else { return download(offer) }
        downloadError = nil
        downloading = .some(nil)
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MindWheel/Updates")
        let app = Bundle.main.bundleURL
        let version = offer.newest.version
        let report = progress ?? { [weak self] in self?.onProgress?($0) }
        reporting = (version, report)
        report(AppUpdateProgress(version: version, phase: .downloading, message: "Downloading MindWheel \(version)…"))
        downloadTask = Task {
            let outcome = await Self.fetch(url, sha256: sha256, name: offer.fileName, into: caches) { fraction in
                Task { @MainActor [weak self] in
                    guard let self, self.downloading != nil else { return }
                    self.downloading = .some(fraction)
                    self.reporting?.report(AppUpdateProgress(version: version, phase: .downloading, fraction: fraction,
                                                             message: "Downloading MindWheel \(version)…"))
                }
            }
            downloading = nil
            guard case .success(let dmg) = outcome else {
                if case .failure(let why) = outcome, !Task.isCancelled, !why.message.isEmpty {
                    downloadError = why.message
                    failed(why.message)
                }
                return
            }
            preparing = true
            report(AppUpdateProgress(version: version, phase: .verifying, message: "Checking that MindWheel \(version) is intact and signed…"))
            let staged = await Task.detached { Self.stage(dmg: dmg, beside: app, version: version) }.value
            preparing = false
            try? FileManager.default.removeItem(at: dmg)
            if let problem = staged {
                if Self.signatureProblems.contains(problem) { refused[version] = problem }
                downloadError = problem
                failed(problem)
                return
            }
            report(AppUpdateProgress(version: version, phase: .installing, message: "Installing MindWheel \(version)…"))
            pendingInstall = true
            report(AppUpdateProgress(version: version, phase: .restarting, message: "Restarting MindWheel to finish the update…"))
            // The sheet closes through its binding first, so it can show again if the quit is called off.
            let shown = self.offer
            self.offer = nil
            let why = await restart()
            // Still running: the quit was called off.
            pendingInstall = false
            self.offer = shown ?? offer
            try? FileManager.default.removeItem(at: AppUpdate.stagedURL(for: app))
            downloadError = why ?? "The update is called off because MindWheel didn't quit. Press Update and Restart again when you're ready."
            failed(downloadError ?? "")
        }
    }

    /// The running install ended without restarting: says why, once.
    private func failed(_ message: String) {
        guard let r = reporting else { return }
        reporting = nil
        r.report(AppUpdateProgress(version: r.version, phase: .failed, message: message))
    }

    /// The running version's update can't go ahead, as a phone's check says it: nil when it can.
    func cannotInstall(_ offer: UpdateOffer?) -> String? {
        if Self.runningVersion == nil || Bundle.main.bundleURL.pathExtension != "app" {
            return "This MindWheel is a development build, so it doesn't update itself. Build it again instead."
        }
        if let why = cannotUpdateInPlace { return why }
        guard let offer else { return nil }
        if offer.sha256 == nil {
            return "MindWheel \(offer.newest.version) has no download for macOS that MindWheel can check, so it can't install it by itself. Get it from the product page on the Mac."
        }
        return refused[offer.newest.version]
    }

    /// Set while MindWheel quits to install an update: at quit the swap script starts instead of a plain relaunch.
    @ObservationIgnored private(set) var pendingInstall = false

    /// Mounts the DMG, copies its MindWheel beside `app` and checks it is MindWheel, the offered version, intact, and
    /// signed by the same team as this one. Returns why not, or nil when it's ready.
    nonisolated static func stage(dmg: URL, beside app: URL, version: String) -> String? {
        let fm = FileManager.default
        let mount = fm.temporaryDirectory.appendingPathComponent("mindwheel-update-\(UUID().uuidString)")
        let staged = AppUpdate.stagedURL(for: app)
        try? fm.removeItem(at: staged)
        guard tool("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path, dmg.path]).status == 0 else {
            return "The downloaded disk image couldn't be opened."
        }
        defer {
            _ = tool("/usr/bin/hdiutil", ["detach", mount.path, "-force"])
            try? fm.removeItem(at: mount)
        }
        let apps = ((try? fm.contentsOfDirectory(atPath: mount.path)) ?? []).filter { $0.hasSuffix(".app") }
        guard let name = apps.first(where: { $0 == app.lastPathComponent }) ?? apps.first else {
            return "The disk image has no app in it."
        }
        guard tool("/usr/bin/ditto", [mount.appendingPathComponent(name).path, staged.path]).status == 0 else {
            try? fm.removeItem(at: staged)
            return "The new version couldn't be copied next to this one."
        }
        let info = NSDictionary(contentsOf: staged.appendingPathComponent("Contents/Info.plist")) as? [String: Any] ?? [:]
        var problem = AppUpdate.problem(info: info, bundleID: Bundle.main.bundleIdentifier ?? "", version: version)
        if problem == nil, tool("/usr/bin/codesign", ["--verify", "--deep", "--strict", staged.path]).status != 0 {
            problem = signatureProblems[0]
        }
        if problem == nil, let mine = signingTeam(app), mine != signingTeam(staged) {
            problem = signatureProblems[1]
        }
        if problem != nil { try? fm.removeItem(at: staged) }
        return problem
    }

    nonisolated static let signatureProblems = [
        "The new version's signature doesn't check out, so it wasn't installed.",
        "The new version is signed by someone else than this one, so it wasn't installed.",
    ]

    /// The signing team, or nil for an ad-hoc signed app.
    nonisolated private static func signingTeam(_ app: URL) -> String? {
        let out = tool("/usr/bin/codesign", ["-dv", app.path]).output
        guard let line = out.split(separator: "\n").first(where: { $0.hasPrefix("TeamIdentifier=") }) else { return nil }
        let id = String(line.dropFirst("TeamIdentifier=".count))
        return id == "not set" ? nil : id
    }

    nonisolated private static func tool(_ path: String, _ args: [String]) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, "") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    /// At quit, when an update is staged: the script that swaps it in once MindWheel has gone, then opens it.
    func startInstallAtQuit(open: [String]) -> Bool {
        let app = Bundle.main.bundleURL
        guard pendingInstall, FileManager.default.fileExists(atPath: AppUpdate.stagedURL(for: app).path) else { return false }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = AppUpdate.swapArguments(pid: ProcessInfo.processInfo.processIdentifier, current: app, open: open)
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        return (try? p.run()) != nil
    }

    /// A staged copy left from an update that didn't go ahead.
    func cleanUpLeftovers() {
        let app = Bundle.main.bundleURL
        try? FileManager.default.removeItem(at: AppUpdate.stagedURL(for: app))
        try? FileManager.default.removeItem(at: AppUpdate.backupURL(for: app))
    }

    func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        downloading = nil
        failed("The update was cancelled on the Mac.")
    }

    /// Streams the file to a temporary place, checks its SHA-256, then moves it to Downloads. A file that doesn't match
    /// is deleted.
    nonisolated static func fetch(_ url: URL, sha256: String, name: String, into folder: URL? = nil,
                                  progress: @escaping @Sendable (Double?) -> Void) async -> Result<URL, DownloadFailure> {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("mindwheel-update-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.setValue(UpdateCheck.userAgent(version: runningVersion), forHTTPHeaderField: "User-Agent")
        do {
            let (bytes, response) = try await session.bytes(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                return .failure(DownloadFailure("The download answered with an error (HTTP \(http.statusCode))."))
            }
            let total = response.expectedContentLength > 0 ? Double(response.expectedContentLength) : nil
            FileManager.default.createFile(atPath: temp.path, contents: nil)
            let handle = try FileHandle(forWritingTo: temp)
            defer { try? handle.close() }
            var buffer = Data()
            buffer.reserveCapacity(1 << 20)
            var written = 0.0
            var reported = -1.0
            for try await byte in bytes {
                buffer.append(byte)
                if buffer.count >= 1 << 20 {
                    try handle.write(contentsOf: buffer)
                    written += Double(buffer.count)
                    buffer.removeAll(keepingCapacity: true)
                    if let total, written / total - reported >= 0.01 {
                        reported = written / total
                        progress(min(1, reported))
                    }
                }
            }
            try handle.write(contentsOf: buffer)
            try handle.close()
        } catch is CancellationError {
            return .failure(DownloadFailure(""))
        } catch {
            return .failure(DownloadFailure(UpdateCheckFailure(error, host: url.host ?? url.absoluteString).message))
        }
        guard UpdateCheck.matches(file: temp, sha256: sha256) else {
            return .failure(DownloadFailure("The download doesn't match the checksum in the update information, so MindWheel deleted it. Try again later, or get it from the product page."))
        }
        let downloads = folder ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        try? FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let dest = UpdateCheck.destination(for: name, in: downloads)
        do {
            try FileManager.default.moveItem(at: temp, to: dest)
        } catch {
            return .failure(DownloadFailure("The download was right, but it couldn't be saved in Downloads: \(error.localizedDescription)"))
        }
        return .success(dest)
    }

    func skip(_ offer: UpdateOffer) {
        UserDefaults.standard.set(offer.newest.version, forKey: Self.skippedVersionKey)
        self.offer = nil
    }

    /// Reads the feed and finds what is newer than this MindWheel: nil when nothing is.
    static func check() async -> Result<UpdateOffer?, UpdateCheckFailure> {
        let url = UpdateCheck.feed(custom: UserDefaults.standard.string(forKey: UpdateCheck.customFeedKey))
        let host = url.host ?? url.absoluteString
        guard let version = runningVersion, let running = AppVersion(version) else { return .failure(.noVersion) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue(UpdateCheck.userAgent(version: version), forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                return .failure(.httpStatus(http.statusCode, host: host))
            }
            return .success(UpdateOffer(feed: try ReleaseFeed.decode(data), running: running, platform: platform))
        } catch {
            return .failure(UpdateCheckFailure(error, host: host))
        }
    }
}

struct DownloadFailure: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

/// What Check for Updates… says when there is nothing to offer.
enum UpdateCheckResult: Equatable {
    case upToDate(String)
    case failed(String)

    var title: String {
        switch self {
        case .upToDate(let version): "MindWheel \(version) is the newest version."
        case .failed: "Couldn't Check for Updates"
        }
    }

    var message: String? {
        if case .failed(let why) = self { return why }
        return nil
    }
}

/// The update popup and the menu check's answer, on the main window, and the check a few seconds after launch.
struct UpdatePrompts: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        @Bindable var updates = model.updates
        content
            .sheet(item: $updates.offer) { UpdateSheet(offer: $0) }
            .alert(
                updates.result?.title ?? "",
                isPresented: Binding(get: { updates.result != nil }, set: { if !$0 { updates.result = nil } }),
                presenting: updates.result
            ) { _ in
                Button("OK", role: .cancel) { updates.result = nil }
            } message: { result in
                if let message = result.message { Text(message) }
            }
            .onAppear { updates.checkAtLaunch() }
    }
}

/// MindWheel → Check for Updates…: brings the main window forward, where the answer shows.
struct CheckForUpdatesButton: View {
    let updates: UpdateChecker
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Check for Updates…") {
            openWindow(id: "main")
            updates.checkNow()
        }
        .disabled(updates.isChecking)
    }
}

/// A newer MindWheel is out: what's new since this one, newest first, and Update and Restart, Download Only, Skip This
/// Version or Later.
struct UpdateSheet: View {
    @Environment(AppModel.self) private var model
    let offer: UpdateOffer

    var body: some View {
        let updates = model.updates
        let grouped = offer.releases.count > 1
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("MindWheel \(offer.newest.version) is available")
                            .font(.title2.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        if offer.newest.beta { BetaChip() }
                    }
                    Text("You have \(offer.running)").foregroundStyle(.secondary)
                }
            }
            if offer.releases.contains(where: { !$0.notes.isEmpty || $0.title != nil }) {
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(offer.releases, id: \.version) { ReleaseNotesView(release: $0, showsVersion: grouped) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                }
                .frame(maxHeight: 320)
            }
            Divider()
            if updates.preparing {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Checking the new version and getting it ready…").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                }
            } else if let progress = updates.downloading {
                HStack(spacing: 10) {
                    if let progress {
                        ProgressView(value: progress).frame(maxWidth: .infinity)
                        Text("\(Int(progress * 100)) %").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    } else {
                        ProgressView().controlSize(.small)
                        Text("Downloading…").font(.callout).foregroundStyle(.secondary)
                        Spacer()
                    }
                    Button("Cancel") { updates.cancelDownload() }.keyboardShortcut(.cancelAction)
                }
            } else {
                if let why = updates.downloadError {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(why, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Open the Product Page") { NSWorkspace.shared.open(UpdateCheck.productPage) }.buttonStyle(.link)
                    }
                }
                FlowLayout(spacing: 10, lineSpacing: 8, centered: false) {
                    Button("Skip This Version") { updates.skip(offer) }
                        .help("MindWheel won't bring up \(offer.newest.version) again when it opens. Check for Updates… still shows it.")
                    Button("Later") { updates.offer = nil; updates.downloadError = nil }
                        .keyboardShortcut(.cancelAction)
                    if offer.sha256 != nil, updates.cannotUpdateInPlace == nil {
                        Button("Download Only") { updates.download(offer) }
                            .help("Downloads it to your Downloads folder, checks it is the right file, and opens it")
                        Button("Update and Restart") { updates.install(offer) { await model.restart(); return nil } }
                            .keyboardShortcut(.defaultAction)
                            .help("Downloads it, checks it is the right file, replaces this MindWheel with it and opens it again")
                    } else {
                        Button("Download") { updates.download(offer) }
                            .keyboardShortcut(.defaultAction)
                            .help(offer.sha256 == nil ? "Opens the download in your browser"
                                  : "Downloads it to your Downloads folder, checks it is the right file, and opens it")
                    }
                }
                if offer.sha256 != nil, let why = updates.cannotUpdateInPlace {
                    Text(why).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(22)
        .frame(minWidth: 360, idealWidth: 520, maxWidth: 560)
    }
}

private struct ReleaseNotesView: View {
    let release: ReleaseFeed.Release
    /// More than one release is newer, so each one's notes go under its version.
    let showsVersion: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let heading {
                Text(heading).font(.headline).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(release.notes.enumerated()), id: \.offset) { _, note in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("•").foregroundStyle(.secondary)
                    Text(note).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var heading: String? {
        guard showsVersion else { return release.title }
        return release.version + (release.beta ? " beta" : "") + (release.title.map { " · \($0)" } ?? "")
    }
}

private struct BetaChip: View {
    var body: some View {
        Text("Beta")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.orange)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.orange.opacity(0.14), in: Capsule())
            .fixedSize()
    }
}

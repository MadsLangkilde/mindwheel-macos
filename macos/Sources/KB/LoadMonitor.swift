import AppKit
import Darwin
import KBCore
import KBEngine
import SwiftUI

/// Every half minute: MindWheel's own CPU use and the Mac's heat. While it is busy or hot, or always when the user
/// asks for it, MindWheel calms down: animations stand still and background checks run a third as often.
extension AppModel {
    static let alwaysCalmKey = "alwaysCalm"
    static let loadInterval: Duration = .seconds(30)

    func startLoadMonitor() {
        guard loadTask == nil else { return }
        startFreezeWatch()
        loadSampledAt = (Self.cpuSeconds(), Date())
        applyCalm()
        loadTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.loadInterval)
                guard let self, !Task.isCancelled else { return }
                self.sampleLoad()
            }
        }
    }

    private func sampleLoad() {
        let cpu = Self.cpuSeconds()
        let now = Date()
        let (lastCPU, lastAt) = loadSampledAt ?? (cpu, now)
        loadSampledAt = (cpu, now)
        let wall = now.timeIntervalSince(lastAt)
        guard wall > 1 else { return }
        let percent = max(0, (cpu - lastCPU) / wall * 100)
        loadCPU = percent
        let info = ProcessInfo.processInfo
        let thermal: Int = switch info.thermalState {
        case .nominal: 0
        case .fair: 1
        case .serious: 2
        case .critical: 3
        @unknown default: 0
        }
        switch loadWatch.add(.init(cpu: percent, thermal: thermal, lowPower: info.isLowPowerModeEnabled), now: now) {
        case .calmed(let reason, let say)?:
            ClaudeChat.log("load: calm, \(reason)")
            if let say, !UserDefaults.standard.bool(forKey: Self.alwaysCalmKey) { notice = say }
        case .eased?:
            ClaudeChat.log("load: eased at \(Int(percent))% CPU")
        case nil:
            break
        }
        applyCalm()
    }

    /// Calm while the watch says so or the user always wants it.
    func applyCalm() {
        let on = loadWatch.calm || UserDefaults.standard.bool(forKey: Self.alwaysCalmKey)
        if calm != on { calm = on }
        engine.calm = on
    }

    var calmReason: String { loadWatch.reason }

    /// The CPU time MindWheel has used since it started, user and system, in seconds.
    static func cpuSeconds() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }
}

/// Hands the app's calm to the views in a window, so pulses and waves stand still while it lasts.
private struct CalmMotionFromModel: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.environment(\.calmMotion, model.calm)
    }
}

extension View {
    func calmMotionFromModel() -> some View { modifier(CalmMotionFromModel()) }
}

/// Settings → General: how busy MindWheel is, and calm for good.
struct LoadSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(AppModel.alwaysCalmKey) private var alwaysCalm = false

    var body: some View {
        Toggle("Always keep MindWheel calm", isOn: $alwaysCalm)
            .onChange(of: alwaysCalm) { _, _ in model.applyCalm() }
        Text("No animations, and background checks (progress, background sessions, stale questions) run a third as often. MindWheel also does this by itself while it uses much of the CPU, the Mac runs hot or is in Low Power Mode.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        LabeledContent("Now") {
            Text(status).foregroundStyle(model.calm ? Color.orange : Color.secondary).fixedSize(horizontal: false, vertical: true)
        }
        LabeledContent("Last freeze") {
            VStack(alignment: .trailing, spacing: 4) {
                Text(freeze).foregroundStyle(model.lastFreeze == nil ? Color.secondary : Color.orange).fixedSize(horizontal: false, vertical: true)
                if let file = model.lastFreeze?.sample {
                    Button("Show the Sample in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                        .buttonStyle(.link)
                }
            }
        }
    }

    private var freeze: String {
        guard let f = model.lastFreeze else { return "None since MindWheel started" }
        return "Stopped answering for \(Int(f.seconds.rounded())) s at \(TranscriptTimes.time(f.at))"
    }

    private var status: String {
        let cpu = model.loadSampledAt == nil ? "not measured yet" : "\(Int(model.loadCPU.rounded()))% CPU"
        if alwaysCalm { return "\(cpu) · calm, as set here" }
        if model.calm { return "\(cpu) · calm, because \(model.calmReason)" }
        return cpu
    }
}

/// Notices when the main thread stops answering: it pings it twice a second from a queue of its own. A stall over two
/// seconds is logged, and the first in ten minutes is sampled (`/usr/bin/sample` on MindWheel itself, while it is
/// still stuck) into ~/Library/Logs/MindWheel, so what froze it can be read afterwards.
final class FreezeWatch: @unchecked Sendable {
    struct Freeze: Equatable {
        var seconds: Double
        var at: Date
        var sample: URL?
    }

    static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/MindWheel", isDirectory: true)
    private static let keep = 10

    private let queue = DispatchQueue(label: "mindwheel.freezewatch", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var sent: Date?
    private var sample: URL?
    private var lastSample = Date.distantPast
    private let report: @MainActor (Freeze) -> Void

    init(report: @escaping @MainActor (Freeze) -> Void) { self.report = report }

    func start() {
        queue.async { [self] in
            guard timer == nil else { return }
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 2, repeating: 0.5)
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            timer = t
        }
    }

    private func tick() {
        let now = Date()
        if let sent {
            if now.timeIntervalSince(sent) > 2, sample == nil, now.timeIntervalSince(lastSample) > 600 {
                lastSample = now
                sample = takeSample(at: now)
            }
            return
        }
        sent = now
        DispatchQueue.main.async { [weak self] in
            self?.queue.async { self?.answered() }
        }
    }

    private func answered() {
        guard let sent else { return }
        let seconds = Date().timeIntervalSince(sent)
        let file = sample
        self.sent = nil
        sample = nil
        guard seconds > 2 else { return }
        let freeze = Freeze(seconds: seconds, at: sent, sample: file)
        let report = report
        DispatchQueue.main.async { MainActor.assumeIsolated { report(freeze) } }
    }

    /// Starts `sample` on this process; it runs on while the main thread is stuck and writes the stacks to a file.
    private func takeSample(at date: Date) -> URL? {
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let old = ((try? fm.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("freeze-") }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        for f in old.dropLast(Self.keep - 1) { try? fm.removeItem(at: f) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        let url = Self.folder.appendingPathComponent("freeze-\(f.string(from: date)).txt")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        p.arguments = [String(ProcessInfo.processInfo.processIdentifier), "3", "-mayDie", "-file", url.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        return url
    }
}

extension AppModel {
    func startFreezeWatch() {
        guard freezeWatch == nil else { return }
        let watch = FreezeWatch { [weak self] freeze in
            guard let self else { return }
            lastFreeze = freeze
            ClaudeChat.log("freeze: main thread stuck \(String(format: "%.1f", freeze.seconds)) s" + (freeze.sample.map { ", sampled to \($0.path)" } ?? ""))
        }
        freezeWatch = watch
        watch.start()
    }
}

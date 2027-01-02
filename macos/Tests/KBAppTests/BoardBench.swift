import AppKit
import Foundation
import SwiftUI
import Testing
@testable import KB
import KBCore
@testable import KBEngine

@MainActor private func ms(_ label: String, _ n: Int = 1, _ work: () -> Void) {
    let t = Date()
    for _ in 0..<n { work() }
    print("BENCH \(label): \(String(format: "%.1f", Date().timeIntervalSince(t) * 1000 / Double(n))) ms")
}

@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["MINDWHEEL_BENCH"] != nil)) func boardBench() async throws {
    let model = AppModel()
    let engine = model.engine
    let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MINDWHEEL_DATA"]!)
    engine.isolate(in: dir)
    var run = FactoryRun(endsAt: nil)
    engine.sessions.loadIfNeeded()
    for i in 0..<294 {
        let r = SessionRecord(id: "s\(i)", title: "#\(i) Task", project: "alpha", claudeSessionID: "c\(i)", workingDirectory: dir.path,
                              created: Date().addingTimeInterval(Double(i) * 60 - 90_000), updated: Date().addingTimeInterval(Double(i) * 60 - 80_000),
                              extraTools: [], messages: (0..<30).map { .init(role: $0 % 2 == 0 ? "user" : "assistant", text: String(repeating: "word \($0) ", count: 60), at: Date()) },
                              role: .lead, about: "wi:\(i)", space: .build)
        engine.sessions.list.append(WorkSession(record: r))
        var t = FactoryTask(workItem: i, title: "A task with a title of some length number \(i)", scope: "alpha", sessionID: "s\(i)")
        if i < 286 { t.finished = Date(); t.outcome = "Merged into main" }
        run.tasks.append(t)
        run.log("Started #\(i) A task", kind: .started, workItem: i)
    }
    run.questions = (0..<109).map { var q = FactoryQuestion(sessionID: "s\($0)", workItem: $0, checkpoint: nil, text: "What now?", options: ["A", "B"]); q.answer = "A"; return q }
    var rules = FactoryRules(); rules.scopes = ["alpha"]
    let f = Factory(id: "f", name: "Bench", rules: rules, run: run)
    engine.factories.loadIfNeeded()
    engine.factories.list = [f]
    engine.tracker.backlog = TrackerBacklog(items: (0..<400).map { .init(id: $0 + 100, title: "Item \($0)", scope: "alpha", mine: true) })
    ms("nextItems", 5) { _ = engine.factories.nextItems(f, backlog: engine.tracker.backlog!) }
    ms("lanes", 5) { _ = engine.factories.lanes(f) }
    ms("boardJSON", 5) { _ = engine.factories.boardJSON(f) }
    print("BENCH board bytes", engine.factories.boardJSON(f).encodedForBench)
    ms("statusJSON", 5) { _ = engine.factories.statusJSON(f) }
    ms("FactoryBoardData", 5) { _ = FactoryBoardData(factory: f, model: model) }
    ms("save", 5) { engine.factories.save() }
    ms("crewSnapshot", 5) { _ = engine.sessions.crewSnapshot() }
    ms("noteDone", 5) { engine.sessions.noteDoneSessions() }
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 1000), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    let host = NSHostingView(rootView: FactoryView(factoryID: "f").background(Color(nsColor: .windowBackgroundColor)).environment(model))
    window.contentView = host
    window.orderFrontRegardless()
    func settle(_ label: String) {
        let t = Date(); var worst = 0.0
        while Date().timeIntervalSince(t) < 0.7 {
            let a = Date()
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            host.layoutSubtreeIfNeeded()
            worst = max(worst, Date().timeIntervalSince(a))
        }
        print("BENCH \(label): worst turn \(Int(worst * 1000)) ms, cpu \(Int((AppModel.cpuSeconds() - cpu) * 1000)) ms"); cpu = AppModel.cpuSeconds()
    }
    var cpu = AppModel.cpuSeconds()
    settle("first")
    settle("idle")
    for n in 0..<5 { engine.sessions.session("s290")!.chat.items.append(.init(role: .assistant, text: "Reading file \(n) which is long enough to wrap over another line in the card", at: Date())); settle("activity \(n)") }
    engine.factories.list[0].run!.tasks[290].finished = Date()
    settle("card moved")
    window.setContentSize(NSSize(width: 1100, height: 900)); settle("resize")

    guard let shots = ProcessInfo.processInfo.environment["MINDWHEEL_SHOTS"] else { return }
    engine.intake.make = { _, _ in try await Task.sleep(for: .seconds(30)); return nil }
    engine.intake.add(TaskIntake(id: "shot", scope: "alpha", titles: ["Dark mode", "Bigger icons", "Export as PDF"], factory: "f"))
    engine.sessions.session("s291")!.limitStopped = true
    for width in [350, 1100] {
        window.setContentSize(NSSize(width: width, height: 1800))
        settle("shot \(width)")
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: shots).appendingPathComponent("mac-\(width).png"))
    }
}

private extension JSONValue { var encodedForBench: Int { RemoteMessage.event(name: "x", data: self).encoded().utf8.count } }

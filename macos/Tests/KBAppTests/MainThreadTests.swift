import Foundation
import Network
import SwiftUI
import Testing
@testable import KB
import KBCore
import KBEngine

private final class Received: @unchecked Sendable {
    private let lock = NSLock()
    private var texts: [String] = []
    func add(_ t: String) { lock.withLock { texts.append(t) } }
    var all: [String] { lock.withLock { texts } }
}

/// A phone's socket opens while the main thread is busy (laying out a big board), and what the phone sends then
/// reaches the server once it takes the connection. Before, the connection was only started on the main thread, and
/// macOS dropped every try the main thread didn't get to within 20 s.
@MainActor @Test func aPhoneConnectsWhileTheMainThreadIsBusyAndIsHeardOnceItIsFree() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("companion-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let port = Int.random(in: 52000...62000)
    let listener = try MacCompanionTransport().listen(port: port, folder: folder)
    var ready = false
    var server: CompanionConnection?
    listener.onState = { if case .ready = $0 { ready = true } }
    listener.onConnection = { server = $0 }
    listener.start()
    defer { listener.cancel() }
    for _ in 0..<200 where !ready { try await Task.sleep(for: .milliseconds(25)) }
    #expect(ready)

    let tls = NWProtocolTLS.Options()
    sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, _, done in done(true) }, DispatchQueue(label: "test.verify"))
    let params = NWParameters(tls: tls)
    params.defaultProtocolStack.applicationProtocols.insert(NWProtocolWebSocket.Options(), at: 0)
    let client = NWConnection(to: .url(URL(string: "wss://127.0.0.1:\(port)/")!), using: params)
    defer { client.cancel() }
    let opened = DispatchSemaphore(value: 0)
    client.stateUpdateHandler = { if case .ready = $0 { opened.signal() } }
    client.start(queue: DispatchQueue(label: "test.client"))

    // The main thread is held up here, as by a long layout pass.
    #expect(opened.wait(timeout: .now() + 10) == .success)
    let sent = DispatchSemaphore(value: 0)
    let context = NWConnection.ContentContext(identifier: "text", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
    client.send(content: Data(#"{"id":"1","method":"hello"}"#.utf8), contentContext: context, isComplete: true,
                completion: .contentProcessed { _ in sent.signal() })
    #expect(sent.wait(timeout: .now() + 5) == .success)
    Thread.sleep(forTimeInterval: 0.3)
    #expect(server == nil)

    for _ in 0..<200 where server == nil { try await Task.sleep(for: .milliseconds(25)) }
    let received = Received()
    try #require(server).start(onText: { received.add($0) }, onBinary: { _ in }, onClose: {})
    for _ in 0..<200 where received.all.isEmpty { try await Task.sleep(for: .milliseconds(25)) }
    #expect(received.all == [#"{"id":"1","method":"hello"}"#])
}

/// A stack finding out how far a board stretches offers it unlimited width; the board answered by counting columns
/// in an infinite width, and MindWheel stopped.
@MainActor @Test func aBoardBesideOtherViewsInAStackLaysOut() {
    let view = HStack(alignment: .top) {
        ScrollView {
            BoardLayout(minColumnWidth: 220) { ForEach(0..<5, id: \.self) { Text("Lane \($0)") } }
        }
        Text("My Work")
    }
    let r = ImageRenderer(content: view.frame(width: 900, height: 400))
    #expect(r.cgImage != nil)
}

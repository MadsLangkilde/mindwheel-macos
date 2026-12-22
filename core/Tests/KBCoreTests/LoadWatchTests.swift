import Foundation
import Testing
@testable import KBCore

@Suite struct LoadWatchTests {
    @Test func calmsAfterSeveralBusySamplesNotOne() {
        var w = LoadWatch()
        #expect(w.add(.init(cpu: 95)) == nil)
        #expect(w.add(.init(cpu: 70)) == nil)
        guard case .calmed(let reason, let say)? = w.add(.init(cpu: 60)) else { Issue.record("didn't calm"); return }
        #expect(reason == "it was using 75% CPU")
        #expect(say?.contains("75% CPU") == true)
        #expect(w.calm)
    }

    @Test func heatAndLowPowerCalmAtOnce() {
        var w = LoadWatch()
        #expect(w.add(.init(cpu: 1, thermal: 2)) == .calmed(reason: "the Mac is running hot", say: LoadWatch.sayingFor("the Mac is running hot")))
        var l = LoadWatch()
        if case .calmed(let reason, _)? = l.add(.init(cpu: 1, lowPower: true)) { #expect(reason == "the Mac is in Low Power Mode") }
        else { Issue.record("didn't calm") }
    }

    @Test func easesOnlyAfterALongQuietSpell() {
        var w = LoadWatch()
        _ = w.add(.init(cpu: 0, thermal: 3))
        for _ in 0..<9 { #expect(w.add(.init(cpu: 5)) == nil) }
        #expect(w.add(.init(cpu: 50)) == nil)
        for _ in 0..<9 { #expect(w.add(.init(cpu: 5)) == nil) }
        #expect(w.add(.init(cpu: 5)) == .eased)
        #expect(!w.calm)
    }

    @Test func saysItAtMostOnceAnHour() {
        var w = LoadWatch()
        let start = Date()
        guard case .calmed(_, let first)? = w.add(.init(cpu: 0, thermal: 2), now: start) else { Issue.record("didn't calm"); return }
        #expect(first != nil)
        for _ in 0..<10 { _ = w.add(.init(cpu: 0), now: start) }
        #expect(!w.calm)
        guard case .calmed(_, let again)? = w.add(.init(cpu: 0, thermal: 2), now: start.addingTimeInterval(600)) else { Issue.record("didn't calm"); return }
        #expect(again == nil)
        for _ in 0..<10 { _ = w.add(.init(cpu: 0), now: start) }
        guard case .calmed(_, let later)? = w.add(.init(cpu: 0, thermal: 2), now: start.addingTimeInterval(3700)) else { Issue.record("didn't calm"); return }
        #expect(later != nil)
    }
}

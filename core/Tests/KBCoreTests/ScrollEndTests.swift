import Testing
@testable import KBCore

struct ScrollEndTests {
    @Test func leavingTakesAScrollAndComingBackTakesTheEnd() {
        #expect(ScrollEnd.atEnd(gap: 40, was: true))
        #expect(!ScrollEnd.atEnd(gap: 80, was: true))
        #expect(!ScrollEnd.atEnd(gap: 40, was: false))
        #expect(ScrollEnd.atEnd(gap: 2, was: false))
        #expect(ScrollEnd.atEnd(gap: -10, was: false))
    }

    @Test func followsOnlyWhenTheEndIsReallyNear() {
        #expect(ScrollEnd.follows(atEnd: true, scrolling: false, gap: 20))
        #expect(!ScrollEnd.follows(atEnd: true, scrolling: false, gap: 300))
        #expect(!ScrollEnd.follows(atEnd: true, scrolling: true, gap: 0))
        #expect(!ScrollEnd.follows(atEnd: false, scrolling: false, gap: 0))
        #expect(ScrollEnd.follows(atEnd: true, scrolling: false, gap: nil))
    }
}

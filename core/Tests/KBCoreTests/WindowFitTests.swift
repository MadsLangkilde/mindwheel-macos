import Foundation
import Testing
@testable import KBCore

@Suite struct WindowFitTests {
    // A 1280×720 point screen with a 25 point menu bar: free from y 0 to 695.
    let screen = CGRect(x: 0, y: 0, width: 1280, height: 695)

    @Test func aWindowThatFitsIsLeftAlone() {
        #expect(WindowFit.fitted(CGRect(x: 100, y: 50, width: 900, height: 600), in: screen) == nil)
        #expect(WindowFit.fitted(screen, in: screen) == nil)
    }

    @Test func aWindowHangingBelowTheScreenShrinksToItKeepingItsTop() {
        // The 1280×800 default, its title bar at the top of the screen and its bottom 105 points below the edge.
        let f = WindowFit.fitted(CGRect(x: 0, y: -105, width: 1280, height: 800), in: screen)
        #expect(f == CGRect(x: 0, y: 0, width: 1280, height: 695))
    }

    @Test func aWindowPartlyOffTheSideMovesBackWithoutShrinking() {
        let f = WindowFit.fitted(CGRect(x: 600, y: 100, width: 900, height: 500), in: screen)
        #expect(f == CGRect(x: 380, y: 100, width: 900, height: 500))
    }

    @Test func aSecondScreenUsesItsOwnCoordinates() {
        let right = CGRect(x: 1280, y: 0, width: 1440, height: 875)
        let f = WindowFit.fitted(CGRect(x: 1400, y: -50, width: 1100, height: 900), in: right)
        #expect(f == CGRect(x: 1400, y: 0, width: 1100, height: 875))
    }
}

import Foundation
import Testing
@testable import KBCore

@Suite struct ConnectionDropTests {
    @Test func knowsAConnectionProblemFromOtherErrors() {
        #expect(ConnectionDrop.matches("API Error: Can't reach the API server — check your internet or DNS (ENOTFOUND)"))
        #expect(ConnectionDrop.matches("API Error: 529 {\"type\":\"overloaded_error\"}"))
        #expect(ConnectionDrop.matches("API Error: 503 Service Unavailable"))
        #expect(ConnectionDrop.matches("Request timed out."))
        #expect(!ConnectionDrop.matches("API Error: 400 invalid_request_error"))
        #expect(!ConnectionDrop.matches("Claude reported an error."))
        #expect(!ConnectionDrop.matches(nil))
    }
}

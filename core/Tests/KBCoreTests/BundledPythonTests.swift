import Foundation
import Testing
@testable import KBCore

@Suite struct BundledPythonTests {
    let resources = URL(fileURLWithPath: "/Applications/MindWheel.app/Contents/Resources")

    @Test func findsItInTheAppsResources() {
        let found = BundledPython.find(resources: resources) { $0 == "/Applications/MindWheel.app/Contents/Resources/python/bin/python3" }
        #expect(found?.path == "/Applications/MindWheel.app/Contents/Resources/python/bin/python3")
        #expect(found.map(BundledPython.isBundled) == true)
        #expect(BundledPython.find(resources: resources) { _ in false } == nil)
        #expect(BundledPython.find(resources: nil) == nil)
    }

    @Test func itComesBeforeTheUsersPython() {
        let user = LoginShell.Resolved(environment: ["PATH": "/usr/bin"], claude: URL(fileURLWithPath: "/c"),
                                       python3: URL(fileURLWithPath: "/usr/bin/python3"), python3Arguments: ["-3"])
        let bundled = resources.appendingPathComponent("python/bin/python3")
        let r = BundledPython.preferring(bundled, in: user)
        #expect(r.python3 == bundled)
        #expect(r.python3Arguments.isEmpty)
        #expect(r.claude == user.claude && r.environment == user.environment)
        #expect(BundledPython.preferring(nil, in: user) == user)
        #expect(!BundledPython.isBundled(URL(fileURLWithPath: "/usr/bin/python3")))
    }
}

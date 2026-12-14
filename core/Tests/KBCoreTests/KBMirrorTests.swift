import Foundation
import Testing
@testable import KBCore

@Suite struct KBMirrorTests {
    @Test func readsStatusAndResults() throws {
        let st = try #require(KBMirrorStatus.parse(#"{"set_up": true, "remote": "git@x:me/kb.git", "branch": "main", "uncommitted": 2, "last_sync": "2026-12-14T10:00:00", "conflict_folders": ["2026-12-14-100000"]}"#))
        #expect(st.isSetUp && st.uncommitted == 2 && st.conflictFolders.count == 1)
        #expect(KBMirrorStatus.parse(#"{"set_up": false}"#)?.isSetUp == false)
        #expect(KBMirrorStatus.parse("nope") == nil)
        let r = try #require(KBMirrorResult.parse(#"{"committed": 1, "received": 3, "conflicts": ["a/facts/x.md"], "pushed": true}"#))
        #expect(r.text.contains("sent 1 changed file,") && r.text.contains("3 changes") && r.text.contains(".mirror-conflicts"))
        #expect(KBMirrorResult(committed: 0, received: 0, conflicts: [], pushed: false).text == "Already in step.")
    }
}

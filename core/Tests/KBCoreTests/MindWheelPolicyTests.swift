import Foundation
import Testing
@testable import KBCore

@Suite struct MindWheelPolicyTests {
    func policy(_ json: String) throws -> MindWheelPolicy { try #require(MindWheelPolicy.parse(Data(json.utf8))) }

    @Test func readsAFile() throws {
        let p = try policy(#"""
        {"tools": {"allow": ["Read"], "deny": ["WebFetch", 3]}, "confirm": ["git.push", "nonsense", "pr.complete"],
         "meetings": {"transcription": false}, "retention": {"transcriptsDays": 30, "pastedImagesDays": true},
         "factories": {"budgetUSD": 12.5}}
        """#)
        #expect(p.allowTools == ["Read"])
        #expect(p.denyTools == ["WebFetch"])
        #expect(p.confirm == ["git.push", "pr.complete"])
        #expect(!p.transcription && p.screenReading)
        #expect(p.transcriptsDays == 30)
        #expect(p.pastedImagesDays == nil)
        #expect(p.factoryBudgetUSD == 12.5)
        #expect(p.needsConfirmation("git.push") && !p.needsConfirmation("git.merge"))
        #expect(MindWheelPolicy.parse(Data("[1]".utf8)) == nil)
        #expect(try policy(#"{"retention": {"transcriptsDays": -3}, "factories": {"budgetUSD": "lots"}}"#).factoryBudgetUSD == nil)
    }

    @Test func theStricterWins() throws {
        let a = try policy(#"{"tools": {"allow": ["Read", "Grep"]}, "confirm": ["git.push"], "retention": {"transcriptsDays": 90}, "factories": {"budgetUSD": 50}}"#)
        let b = try policy(#"{"tools": {"allow": ["Read"], "deny": ["WebFetch"]}, "confirm": ["*"], "meetings": {"screenReading": false}, "retention": {"transcriptsDays": 30}}"#)
        let m = MindWheelPolicy.merged([a, b])
        #expect(m.allowTools == ["Read"])
        #expect(m.denyTools == ["WebFetch"])
        #expect(m.confirm == ["*", "git.push"])
        #expect(m.needsConfirmation("tracker.write"))
        #expect(m.transcription && !m.screenReading)
        #expect(m.transcriptsDays == 30)
        #expect(m.factoryBudgetUSD == 50)
        #expect(MindWheelPolicy.merged([]) == MindWheelPolicy())
    }

    @Test func findsTheInstanceAndRepositoryFiles() {
        let files: Set<String> = ["/kb/mindwheel-policy.json", "/code/app/.git", "/code/app/knowledgebase/mindwheel-policy.json"]
        let found = MindWheelPolicy.files(root: URL(fileURLWithPath: "/kb"),
                                          folders: [URL(fileURLWithPath: "/code/app/src/ui"), URL(fileURLWithPath: "/code/app")],
                                          exists: files.contains)
        #expect(found.map(\.path) == ["/kb/mindwheel-policy.json", "/code/app/knowledgebase/mindwheel-policy.json"])
        #expect(MindWheelPolicy.repositoryRoot(of: URL(fileURLWithPath: "/elsewhere"), exists: files.contains) == nil)
    }

    @Test func grantsForWhatTheUserAllowed() throws {
        #expect(PolicyGrants.commands(in: ["Bash(Push it\tgit push origin main)", "Write(a.txt)", "Bash(ls)"]) == ["git push origin main", "ls"])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("grants-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let old = Date().addingTimeInterval(-3600)
        PolicyGrants.add(["git push"], session: "s0", crewDirectory: dir, now: old)
        PolicyGrants.add(["git push origin main"], session: "s1", crewDirectory: dir)
        let data = try Data(contentsOf: dir.appendingPathComponent(PolicyGrants.fileName))
        let grants = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: String]])
        #expect(grants.map { $0["session"] } == ["s1"])
        #expect(grants.first?["command"] == "git push origin main")
    }
}

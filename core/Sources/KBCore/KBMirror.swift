import Foundation

/// `kb mirror`'s answers (scripts/kb_mirror.py): one person's knowledge base kept in step between their Macs through a
/// git remote they own.
public struct KBMirrorStatus: Equatable, Sendable {
    public var isSetUp: Bool
    public var remote: String?
    public var branch: String?
    public var uncommitted: Int
    public var lastSync: String?
    public var conflictFolders: [String]

    public static func parse(_ json: String) -> KBMirrorStatus? {
        guard let data = json.data(using: .utf8), let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return KBMirrorStatus(isSetUp: o["set_up"] as? Bool ?? false, remote: o["remote"] as? String, branch: o["branch"] as? String,
                              uncommitted: o["uncommitted"] as? Int ?? 0, lastSync: o["last_sync"] as? String,
                              conflictFolders: o["conflict_folders"] as? [String] ?? [])
    }
}

public struct KBMirrorResult: Equatable, Sendable {
    public var committed: Int
    public var received: Int
    public var conflicts: [String]
    public var pushed: Bool

    public static func parse(_ json: String) -> KBMirrorResult? {
        guard let data = json.data(using: .utf8), let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return KBMirrorResult(committed: o["committed"] as? Int ?? 0, received: o["received"] as? Int ?? 0,
                              conflicts: o["conflicts"] as? [String] ?? [], pushed: o["pushed"] as? Bool ?? false)
    }

    public var text: String {
        var bits: [String] = []
        if committed > 0 { bits.append("sent \(committed) changed file\(committed == 1 ? "" : "s")") }
        if received > 0 { bits.append("took \(received) change\(received == 1 ? "" : "s") from your other Macs") }
        var t = bits.isEmpty ? "Already in step." : "In step: " + bits.joined(separator: ", ") + "."
        if !conflicts.isEmpty {
            t += " \(conflicts.count) file\(conflicts.count == 1 ? " was" : "s were") changed on both sides: this Mac's version stays, and the other is kept in .mirror-conflicts."
        }
        return t
    }
}

extension KBCLI {
    public func mirrorStatus() async -> KBMirrorStatus? {
        let r = await result(["mirror", "status", "--json"])
        return r.status == 0 ? KBMirrorStatus.parse(r.stdout) : nil
    }

    public func mirrorSync() async -> Result<KBMirrorResult, KBCLIError> {
        let args = ["mirror", "sync", "--json"]
        let r = await result(args)
        if r.status == 0, let parsed = KBMirrorResult.parse(r.stdout) { return .success(parsed) }
        return .failure(KBCLIError(arguments: args, status: r.status, stderr: r.stderr.isEmpty ? r.stdout : r.stderr))
    }

    public func mirrorSetup(remote: String, join: Bool) async -> Result<String, KBCLIError> {
        let args = ["mirror", "setup", "--remote", remote] + (join ? ["--join"] : [])
        let r = await result(args)
        if r.status == 0 { return .success(r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return .failure(KBCLIError(arguments: args, status: r.status, stderr: r.stderr.isEmpty ? r.stdout : r.stderr))
    }
}

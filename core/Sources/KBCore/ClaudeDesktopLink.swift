import Foundation

/// Making MindWheel's knowledge base usable from Claude desktop: the `kb mcp` server in its config, and handing a
/// session over to it.
public enum ClaudeDesktopLink {
    public static let serverName = "mindwheel"

    /// Claude desktop's config on a Mac.
    public static func configURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
    }

    /// The `mcpServers` entry that runs `kb mcp` with `python` on this knowledge base.
    public static func entry(python: String, pluginRoot: String, kbRoot: String) -> [String: Any] {
        ["command": python, "args": [pluginRoot + "/scripts/kb.py", "mcp"], "env": ["KB_ROOT": kbRoot]]
    }

    public enum MergeError: Error, Equatable {
        /// The file is there but isn't a JSON object: it is left alone.
        case unreadable
    }

    /// `existing` with MindWheel's entry added or replaced; everything else in the file kept as it was.
    public static func merged(_ existing: Data?, entry: [String: Any]) throws -> Data {
        var config: [String: Any] = [:]
        if let existing, !existing.allSatisfy({ $0 == 0x20 || $0 == 0x0a || $0 == 0x0d || $0 == 0x09 }) {
            guard let object = try? JSONSerialization.jsonObject(with: existing) as? [String: Any] else { throw MergeError.unreadable }
            config = object
        }
        var servers = config["mcpServers"] as? [String: Any] ?? [:]
        servers[serverName] = entry
        config["mcpServers"] = servers
        return try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// Whether Claude desktop's config has MindWheel's server.
    public static func isLinked(_ existing: Data?) -> Bool {
        guard let existing, let object = try? JSONSerialization.jsonObject(with: existing) as? [String: Any],
              let servers = object["mcpServers"] as? [String: Any] else { return false }
        return servers[serverName] != nil
    }

    /// `claude` arguments that hand session `sessionID` to Claude desktop; nil when this Claude Code can't.
    public static func handoffArguments(sessionID: String, capabilities: ClaudeCapabilities?) -> [String]? {
        guard capabilities?.options.contains("--desktop") == true else { return nil }
        return ["--resume", sessionID, "--desktop"]
    }

    /// The handoff run in a pseudo-terminal by `script`: `--desktop` refuses to run with its output redirected.
    public static func inTerminal(_ executable: String, _ arguments: [String]) -> (executable: String, arguments: [String]) {
        ("/usr/bin/script", ["-q", "/dev/null", executable] + arguments)
    }

    /// What the handoff printed, as plain text: no colour codes, no echoed end-of-input.
    public static func plainOutput(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "^D", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

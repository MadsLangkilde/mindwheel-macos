import Foundation

/// A slash command as Claude Code describes it in its `commands_changed` line: built in, or a skill or command.
public struct CommandInfo: Codable, Equatable, Sendable {
    public var name: String
    public var description: String
    public var argumentHint: String?
    public var builtin: Bool

    public init(name: String, description: String, argumentHint: String? = nil, builtin: Bool = false) {
        self.name = name
        self.description = description
        self.argumentHint = argumentHint
        self.builtin = builtin
    }
}

/// The slash commands a session can run, and a slash command at the start of a message.
public enum SlashCommands {
    /// The commands of a `system` line with subtype `commands_changed`, without Claude Code's internal ones and those
    /// it says are removed or renamed.
    public static func parse(commandsChanged json: [String: Any]) -> [CommandInfo] {
        (json["commands"] as? [[String: Any]] ?? []).compactMap { c in
            guard let name = c["name"] as? String, !name.isEmpty else { return nil }
            let description = (c["description"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let hint = (c["argumentHint"] as? String)?.trimmingCharacters(in: .whitespaces)
            let info = CommandInfo(name: name, description: description, argumentHint: hint?.isEmpty == false ? hint : nil,
                                   builtin: c["builtin"] as? Bool ?? false)
            return isHidden(info) ? nil : info
        }
    }

    static func isHidden(_ c: CommandInfo) -> Bool {
        let d = c.description.lowercased()
        return c.name.hasPrefix("_") || hiddenNames.contains(c.name) || d.hasPrefix("(removed)") || d.hasPrefix("renamed to ")
    }

    /// Commands for Claude Code's own internals, never for a person to type.
    static let hiddenNames: Set<String> = ["workflow-launch-exec", "heapdump"]

    /// Claude Code's built-in commands, until a session has reported its own list: what the box suggests before any
    /// session on this Mac has started.
    public static let builtins: [CommandInfo] = [
        ("usage", "Show session cost, plan usage, and what's contributing to your limits", nil),
        ("context", "Show current context usage", nil),
        ("compact", "Free up context by summarizing the conversation so far", "<optional custom summarization instructions>"),
        ("clear", "Start a new session with empty context", nil),
        ("model", "Set the AI model for Claude Code", "<model>"),
        ("effort", "Set the model's effort level", "<low|medium|high|xhigh|max|auto>"),
        ("fast", "Toggle fast mode", "[on|off]"),
        ("mcp", "Manage MCP servers", "[reconnect|enable|disable [<server>|all]]"),
        ("code-review", "Review the current diff, or a PR, branch or path, for correctness bugs", "[low|medium|high|xhigh|max] [<target>]"),
        ("security-review", "Complete a security review of the pending changes on the current branch", nil),
        ("simplify", "Review the changed code for reuse, simplification and efficiency, then apply the fixes", "[<target>]"),
        ("init", "Initialize a new CLAUDE.md file with codebase documentation", nil),
        ("doctor", "Health-check the Claude Code setup and fix issues", nil),
        ("debug", "Enable debug logging for this session and help diagnose issues", "[issue description]"),
        ("loop", "Run a prompt or slash command on a recurring interval", "[interval] [prompt]"),
        ("goal", "Set a goal and keep working until the condition is met", nil),
        ("recap", "Generate a one-line session recap now", nil),
        ("insights", "Generate a report analyzing your Claude Code sessions", nil),
        ("reload-skills", "Pick up skills added or changed on disk during this session", nil),
        ("reload-plugins", "Activate pending plugin changes in the current session", nil),
        ("rename", "Rename the current conversation", "[name]"),
    ].map { CommandInfo(name: $0.0, description: $0.1, argumentHint: $0.2, builtin: true) }

    /// A message that starts with a slash command (`/usage`, `/mindwheel:calendar now`): the command and the rest.
    /// A path such as `/Users/me` is not one.
    public static func leading(_ text: String) -> (command: String, rest: String)? {
        guard text.hasPrefix("/") else { return nil }
        let token = text.prefix { !$0.isWhitespace }
        let name = token.dropFirst()
        guard let first = name.first, first.isLetter || first.isNumber,
              name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ":" || $0 == "." }),
              !name.hasSuffix(":"), !name.hasSuffix(".") else { return nil }
        return (String(token), String(text.dropFirst(token.count)))
    }
}

import Foundation
import Testing
@testable import KBCore

struct SlashCommandTests {
    static let commandsChanged = #"""
    {"type":"system","subtype":"commands_changed","session_id":"s","commands":[
      {"name":"compact","description":"Free up context by summarizing the conversation so far","argumentHint":"<optional custom summarization instructions>","builtin":true},
      {"name":"usage","description":"Show session cost, plan usage, and what's contributing to your limits","argumentHint":"","builtin":true},
      {"name":"agents","description":"(removed) Ask Claude to create/manage subagents","builtin":true},
      {"name":"extra-usage","description":"Renamed to /usage-credits","builtin":true},
      {"name":"__remote-workflow","description":"Run the workflow script","builtin":true},
      {"name":"tools:deploy","description":"(Tools) Ship the app","argumentHint":"[env]"},
      {"name":"release-notes","description":"Write the release notes"}
    ]}
    """#

    @Test func commandsChangedGivesTheCommandsDescribed() {
        let lines = ClaudeStreamLine.parse(Self.commandsChanged.replacingOccurrences(of: "\n", with: ""))
        guard case .commandInfos(let list) = lines.first else { Issue.record("no commands: \(lines)"); return }
        #expect(list.map(\.name) == ["compact", "usage", "tools:deploy", "release-notes"])
        #expect(list[0].argumentHint == "<optional custom summarization instructions>")
        #expect(list[1].argumentHint == nil)
        #expect(list[1].builtin)
        #expect(!list[2].builtin)
    }

    @Test func builtInsAreSuggestedBeforeASessionStarts() {
        let all = SkillCatalog.withKnown([], known: SlashCommands.builtins, seen: &Self.none)
        #expect(SkillCatalog.matches(all, query: "u").first?.command == "/usage")
        #expect(SkillCatalog.matches(all, query: "usa").first?.command == "/usage")
        #expect(all.first { $0.name == "usage" }?.description.isEmpty == false)
    }
    nonisolated(unsafe) static var none = Set<String>()

    @Test func knownCommandsDescribeSkillsWithoutOne() {
        let file = SkillInfo(name: "deploy", description: "", source: .plugin, plugin: "tools", path: "/x/SKILL.md")
        var seen: Set<String> = ["/tools:deploy"]
        let known = [CommandInfo(name: "tools:deploy", description: "Ship the app", argumentHint: "[env]"),
                     CommandInfo(name: "usage", description: "Show usage", builtin: true)]
        let all = SkillCatalog.withKnown([file], known: known, seen: &seen)
        #expect(all.count == 2)
        #expect(all[0].description == "Ship the app")
        #expect(all[0].argumentHint == "[env]")
        #expect(all[0].path == "/x/SKILL.md")
        #expect(all[1].command == "/usage")
        #expect(all[1].source == .command)
    }

    @Test func matchesFindWordsAndLettersInOrder() {
        let skills = [SkillInfo(name: "code-review", description: "Review the diff", source: .command),
                      SkillInfo(name: "compact", description: "Free up context", source: .command),
                      SkillInfo(name: "context", description: "Show context usage", source: .command)]
        #expect(SkillCatalog.matches(skills, query: "rev").map(\.command) == ["/code-review"])
        #expect(SkillCatalog.matches(skills, query: "cmpt").map(\.command) == ["/compact"])
        #expect(SkillCatalog.matches(skills, query: "co").map(\.command) == ["/code-review", "/compact", "/context"])
        #expect(SkillCatalog.matches(skills, query: "usage").map(\.command) == ["/context"])
    }

    @Test func aLeadingCommandIsFoundButNotAPath() {
        #expect(SlashCommands.leading("/usage")?.command == "/usage")
        #expect(SlashCommands.leading("/mindwheel:calendar now")?.command == "/mindwheel:calendar")
        #expect(SlashCommands.leading("/mindwheel:calendar now")?.rest == " now")
        #expect(SlashCommands.leading("/Users/me/file.txt is broken") == nil)
        #expect(SlashCommands.leading("/ hello") == nil)
        #expect(SlashCommands.leading("hello /usage") == nil)
    }

    @Test func aSyntheticReplyIsFormattedAndAModelsIsNot() {
        let text = "Current session: 27% used · resets 8pm\nCurrent week: 98% used\nWhat now?\n  Top: a"
        func line(_ model: String) -> String {
            let obj: [String: Any] = ["type": "assistant", "message": ["model": model, "content": [["type": "text", "text": text]]]]
            return String(decoding: try! JSONSerialization.data(withJSONObject: obj), as: UTF8.self)
        }
        guard case .text(let synthetic) = ClaudeStreamLine.parse(line("<synthetic>")).first,
              case .text(let real) = ClaudeStreamLine.parse(line("claude-opus-5-5")).first else { Issue.record("no text"); return }
        #expect(synthetic.contains("```meters"))
        #expect(real == text)
    }
}

struct CommandOutputTests {
    static let usage = """
    You are currently using your subscription to power your Claude Code usage

    Current session: 27% used · 1h 53m of 5h · resets Dec 15 at 8:30pm (Europe/Copenhagen)
    Current week (all models): 98% used · day 7 of 7 · resets Dec 16 at 12am (Europe/Copenhagen)

    What's contributing to your usage?
    Approximate · sessions on this machine only · shares overlap

    Last 24h · 2839 requests · 97 sessions
      89%  Check which models your subagents use · share covers whole sessions, not only subagents
      63%  Start fresh when you switch tasks · run /clear
      Top skills: /deploy 4%, /review 1%
      Top plugins: tools 2%
    """

    @Test func usageBecomesBarsHeadingsAndALists() {
        let md = CommandOutput.markdown(Self.usage)
        let blocks = MarkdownBlocks.parse(md)
        let meters = blocks.compactMap { b -> [Meter]? in if case .meters(let m) = b { return m } else { return nil } }
        #expect(meters.count == 2)
        #expect(meters[0].map(\.label) == ["Current session", "Current week (all models)"])
        #expect(meters[0][0].fraction == 0.27)
        #expect(meters[0][0].detail == "1h 53m of 5h · resets Dec 15 at 8:30pm (Europe/Copenhagen)")
        #expect(meters[1].map(\.label) == ["Check which models your subagents use", "Start fresh when you switch tasks"])
        #expect(meters[1][1].detail == "run /clear")
        #expect(md.contains("**What's contributing to your usage?**"))
        #expect(md.contains("**Last 24h** · 2839 requests · 97 sessions"))
        #expect(md.contains("- **Top skills:** /deploy 4%, /review 1%"))
        #expect(md.hasPrefix("You are currently using your subscription"))
    }

    @Test func shortTextAndErrorsStayAsTheyAre() {
        #expect(CommandOutput.markdown("API Error: Connection refused") == "API Error: Connection refused")
        #expect(CommandOutput.markdown("Compacted. ctrl+o to see the summary") == "Compacted. ctrl+o to see the summary")
    }

    @Test func markdownKeepsItsWordsAndGetsBarsForAmounts() {
        let md = "## Context Usage\n\n**Model:** opus\n**Tokens:** 32.5k / 1m (3%)\n\n| A | B |\n|---|---|\n| x | y |"
        let out = CommandOutput.markdown(md)
        #expect(out.contains("**Model:** opus"))
        #expect(out.contains("```meters\nTokens | 3% | 32.5k / 1m\n```"))
        #expect(out.contains("| x | y |"))
    }

    @Test func metersParseAmountsAndDetails() {
        #expect(Meter.parse("Tokens | 32.5k / 1m")?.fraction == 0.0325)
        #expect(Meter.parse("Done | 3/4 | three of four")?.detail == "three of four")
        #expect(Meter.parse("Over | 140%")?.fraction == 1)
        #expect(Meter.parse("No amount | soon") == nil)
        let blocks = MarkdownBlocks.parse("Before\n\n```meters\nSession | 27% | resets 8pm\nWeek | 98%\n```")
        #expect(blocks.last == .meters([Meter(label: "Session", fraction: 0.27, amount: "27%", detail: "resets 8pm"),
                                        Meter(label: "Week", fraction: 0.98, amount: "98%")]))
    }
}

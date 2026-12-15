import Foundation
import Testing
@testable import KBCore

@Suite struct SessionProgressTests {
    @Test func readsTheSkillAndItsProcedure() {
        #expect(SessionProgress.skillName("/twin-overwatch start these: https://x") == "twin-overwatch")
        #expect(SessionProgress.skillName("/mindwheel:create-pbi 12") == "mindwheel:create-pbi")
        #expect(SessionProgress.skillName("Fix the login") == nil)
        let skill = """
        ---
        name: twin
        ---
        # Twin overwatch
        ## 1. Plan
        0. **Task branch:** switch to it.
        Some prose.
        ```bash
        # not a heading
        ```
        ## 2. Prepare and start the platform sessions
        1. **Prepare the worktrees**, on their own:
        """
        #expect(SessionProgress.outline(skill: skill) == """
        # Twin overwatch
        ## 1. Plan
          0. **Task branch:**
        ## 2. Prepare and start the platform sessions
          1. **Prepare the worktrees**
        """)
    }

    @Test func parsesWhatClaudeSays() throws {
        let p = try #require(SessionProgress.parse(#"Here: {"steps": ["Plan", "Start platform sessions", "Build", "Open PRs"], "current": 0, "now": "Mapping the Android app", "next": "Write plan.md", "done": false}"#))
        #expect(p.currentTitle == "Plan" && p.position == "Step 1 of 4" && p.next == "Write plan.md" && !p.done)
        #expect(SessionProgress.parse(#"{"steps": ["One"], "current": 0, "now": "x"}"#) == nil)
        #expect(SessionProgress.parse(#"{"steps": ["A", "B"], "current": 9, "now": "x", "next": ""}"#)?.current == 1)
        #expect(SessionProgress.parse(#"{"steps": ["A", "B"], "current": 9, "now": "x", "next": ""}"#)?.next == nil)
    }

    @Test func thePromptKeepsTheStepsItHad() {
        let previous = SessionProgress(steps: ["Plan", "Build"], current: 0, now: "x")
        let p = SessionProgress.prompt(task: "/twin-overwatch go", skill: "twin-overwatch", outline: "## 1. Plan",
                                       said: [.init(who: "Claude", text: "Writing plan.md")], previous: previous, busy: true)
        #expect(p.contains("## 1. Plan") && p.contains("1. Plan; 2. Build") && p.contains("working right now"))
    }
}

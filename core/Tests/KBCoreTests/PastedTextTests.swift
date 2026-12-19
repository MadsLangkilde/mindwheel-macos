import Foundation
import Testing
@testable import KBCore

struct PastedTextTests {
    let long = (1...12).map { "line \($0)" }.joined(separator: "\n")

    @Test func longPastesBecomeTokens() {
        #expect(PastedText.isLong(long))
        #expect(!PastedText.isLong("a short\nanswer"))
        #expect(PastedText.isLong(String(repeating: "x", count: 900)))
        #expect(PastedText(long).label == "Pasted text · 12 lines")
        #expect(PastedText("one\n").label == "Pasted text · 1 line")
        #expect(PastedText(long, number: 2).token == "[Pasted text #2 · 12 lines]")
        let first = PastedText.next(long, after: [])
        #expect(first.number == 1 && PastedText.next(long, after: [first, PastedText(long, number: 4)]).number == 5)
    }

    @Test func theBlockFormatIsExact() {
        let p = PastedText("a\nb\n", number: 1)
        #expect(p.block == "<pasted-text lines=\"2\">\na\nb\n</pasted-text>")
        let sent = PastedText.message(withTokens: "Look at \(p.token) please", pastes: [p])
        #expect(sent == "Look at\n<pasted-text lines=\"2\">\na\nb\n</pasted-text>\nplease")
        #expect(PastedText.message(withTokens: "Before\n\(p.token)\nAfter", pastes: [p])
            == "Before\n<pasted-text lines=\"2\">\na\nb\n</pasted-text>\nAfter")
    }

    @Test func aMessageRoundTripsToItsSegments() {
        let p = PastedText(long, number: 1)
        let sent = PastedText.message(withTokens: "Look at this:\n\(p.token)\nWhat is wrong?", pastes: [p])
        #expect(PastedText.segments(of: sent) == [.text("Look at this:"), .paste(text: long, lines: 12), .text("What is wrong?")])
        #expect(PastedText.segments(of: PastedText.message(withTokens: p.token, pastes: [p])) == [.paste(text: long, lines: 12)])
        #expect(PastedText.segments(of: "Just words") == [.text("Just words")])
        #expect(!PastedText.hasBlocks("Just words") && PastedText.hasBlocks(sent))
        #expect(PastedText.plain(sent) == "Look at this:\n[Pasted text · 12 lines]\nWhat is wrong?")
    }

    @Test func severalPastesKeepTheirPlaces() {
        let a = PastedText(long, number: 1)
        let b = PastedText.next("x\ny\nz\n1\n2\n3\n4\n5", after: [a])
        let sent = PastedText.message(withTokens: "\(a.token) then \(b.token) end", pastes: [a, b])
        #expect(PastedText.segments(of: sent) == [.paste(text: long, lines: 12), .text("then"),
                                                  .paste(text: "x\ny\nz\n1\n2\n3\n4\n5", lines: 8), .text("end")])
    }

    @Test func aClosingTagInsideIsEscaped() {
        let tricky = "<pasted-text lines=\"1\">\nfake\n</pasted-text>\nmore"
        let p = PastedText(tricky, number: 1)
        #expect(p.block.contains("<\\/pasted-text>\nmore\n</pasted-text>"))
        #expect(PastedText.segments(of: PastedText.message(withTokens: p.token, pastes: [p])) == [.paste(text: tricky, lines: 4)])
    }

    @Test func aDeletedTokenDropsItsPaste() {
        let a = PastedText(long, number: 1), b = PastedText(long, number: 2)
        let typed = "Only \(b.token)"
        #expect(PastedText.kept([a, b], in: typed) == [b])
        let sent = PastedText.message(withTokens: typed, pastes: [a, b])
        #expect(PastedText.segments(of: sent) == [.text("Only"), .paste(text: long, lines: 12)])
        #expect(!sent.contains("[Pasted text"))
    }

    @Test func aSentMessageComesBackAsTokens() {
        let p = PastedText(long, number: 1)
        let sent = PastedText.message(withTokens: "See \(p.token) now", pastes: [p])
        let back = PastedText.editable(sent, after: [PastedText(long, number: 3)])
        #expect(back.text == "See\n[Pasted text #4 · 12 lines]\nnow")
        #expect(back.pastes.map(\.text) == [long] && back.pastes.map(\.number) == [4])
        #expect(PastedText.message(withTokens: back.text, pastes: back.pastes) == PastedText.message(withTokens: "See\n" + back.pastes[0].token + "\nnow", pastes: back.pastes))
    }

    @Test func backspaceAtATokensEdgeTakesTheWholeToken() {
        let p = PastedText(long, number: 1)
        let box = "Why does \(p.token) fail?"
        let backspaced = "Why does \(p.token.dropLast()) fail?"
        #expect(PastedText.removingBrokenToken(old: box, new: backspaced, pastes: [p]) == "Why does  fail?")
        let deleted = "Why does \(p.token.dropFirst()) fail?"
        #expect(PastedText.removingBrokenToken(old: box, new: deleted, pastes: [p]) == "Why does  fail?")
        #expect(PastedText.removingBrokenToken(old: box, new: "Why doe \(p.token) fail?", pastes: [p]) == nil)
        #expect(PastedText.removingBrokenToken(old: box, new: "Why does  fail?", pastes: [p]) == nil)
    }

    @Test func textBesideABlockIsTrimmedAtItsEdges() {
        let msg = "Why does  \n<pasted-text lines=\"1\">\nx\n</pasted-text>\n  fail?"
        #expect(PastedText.segments(of: msg) == [.text("Why does"), .paste(text: "x", lines: 1), .text("fail?")])
    }

    @Test func anUnclosedBlockIsJustText() {
        let broken = "<pasted-text lines=\"3\">\na\nb"
        #expect(PastedText.segments(of: broken) == [.text(broken)])
    }

    @Test func aLongInsertIsTakenOutOfTheBox() throws {
        let r = try #require(PastedText.takeLongInsert(old: "Hi ", new: "Hi " + long))
        #expect(r.kept == "Hi " && r.pasted == long)
        let mid = try #require(PastedText.takeLongInsert(old: "ab", new: "a" + long + "b"))
        #expect(mid.kept == "ab" && mid.pasted == long)
        #expect(PastedText.takeLongInsert(old: "Hi", new: "Hi there") == nil)
        #expect(PastedText.takeLongInsert(old: "abc", new: "x" + long) == nil)
    }
}

struct CaptureBlockTests {
    @Test func captureBlocksComeOutOfTheText() {
        let reply = "Open it below.\n\n```capture\nhttps://example.com/a\n```"
        let c = MarkdownBlocks.captures(reply)
        #expect(c.urls == ["https://example.com/a"])
        #expect(c.rest == "Open it below.")
        #expect(MarkdownBlocks.captures("No links.").urls.isEmpty)
    }

    @Test func aSharedPageSaysWhereItsTextIs() {
        let p = PageCapture(url: "https://example.com/doc", title: " Plan ", text: "one two three")
        #expect(p.name == "Plan" && p.words == 3)
        #expect(p.display == "🌐 Shared “Plan” (3 words)")
        #expect(p.message(path: "/tmp/x.md", browser: "the app").contains("`/tmp/x.md`"))
        #expect(p.fileName.hasSuffix("-plan.md"))
    }
}

struct BackgroundSessionTests {
    @Test func agentsListsTheBackgroundSessions() {
        let json = #"[{"id":"a1","cwd":"/r","kind":"background","startedAt":1796981944326,"sessionId":"s1","name":"twin-ios","state":"blocked","pid":4242},{"id":"b","kind":"interactive","sessionId":"s2","status":"busy"}]"#
        let list = BackgroundSession.parse(Data(json.utf8))
        #expect(list.map(\.id) == ["a1"])
        #expect(BackgroundSession.crewState(list[0].state) == .blocked)
        #expect(BackgroundSession.crewState("failed") == .stopped)
    }

    @Test func namesWithShellVariablesMatch() {
        #expect(BackgroundSpawn.matches("twin-*-400123", "twin-android-400123"))
        #expect(BackgroundSpawn.matches("twin-ios", "TWIN-IOS"))
        #expect(!BackgroundSpawn.matches("twin-*-400123", "twin-ios-1"))
        let at = Date()
        let s = BackgroundSession(id: "a", sessionID: "x", cwd: "", name: "late", state: "", startedAt: at.addingTimeInterval(600))
        #expect(BackgroundSpawn.adopt([BackgroundSpawn(lead: "l", names: [], at: at)], sessions: [s], known: []).isEmpty)
    }

    @Test func transcriptsReadAsTheConversation() {
        let lines = [
            #"{"type":"user","message":{"content":"<command-message>twin</command-message>\n<command-name>/twin</command-name>\n<command-args>PBI 1</command-args>"}}"#,
            #"{"type":"user","isMeta":true,"message":{"content":[{"type":"text","text":"skill body"}]}}"#,
            #"{"type":"user","message":{"content":[{"type":"tool_result","content":"x"}]}}"#,
            #"{"type":"assistant","isSidechain":true,"message":{"content":[{"type":"text","text":"sub"}]}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"thinking","thinking":"hm"},{"type":"text","text":"Done."}]}}"#,
        ]
        let e = ClaudeTranscript.entries(lines)
        #expect(e.map(\.text) == ["/twin PBI 1", "Done."])
    }
}

struct BackgroundPromptTests {
    @Test func aNewMCPServerPromptReadsAsAQuestionWithItsChoices() throws {
        let logs = "Session 03c08e5d · twin-ios-400123\n\u{1B}7\u{1B}8\n\n\u{1B}[38;2;255;193;7m────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────\u{1B}[39m\n\n\u{1B}[3G\u{1B}[38;2;255;193;7m\u{1B}[1mNew\u{1B}[7GMCP\u{1B}[11Gserver\u{1B}[18Gfound\u{1B}[24Gin\u{1B}[27Gthis\u{1B}[32Gproject:\u{1B}[41Gado\u{1B}[22m\u{1B}[39m\n\n\n\n\u{1B}[3GMCP\u{1B}[7Gservers\u{1B}[15Gmay\u{1B}[19Gexecute\u{1B}[27Gcode\u{1B}[32Gor\u{1B}[35Gaccess\u{1B}[42Gsystem\u{1B}[49Gresources.\u{1B}[60GAll\u{1B}[64Gtool\u{1B}[69Gcalls\u{1B}[75Grequire\u{1B}[83Gapproval.\u{1B}[93GLearn\u{1B}[99Gmore\u{1B}[104Gin\u{1B}[107Gthe\u{1B}[111GMCP\u{1B}[115Gdocumentation.\n\n\n\n\u{1B}[5GUse\u{1B}[9Gthis\u{1B}[14GMCP\u{1B}[18Gserver\n\n\u{1B}[5GUse\u{1B}[9Gthis\u{1B}[14Gand\u{1B}[18Gall\u{1B}[22Gfuture\u{1B}[29GMCP\u{1B}[33Gservers\u{1B}[41Gin\u{1B}[44Gthis\u{1B}[49Gproject\n\n\u{1B}[3G\u{1B}[38;2;177;185;249m❯\u{1B}[5GContinue\u{1B}[14Gwithout\u{1B}[22Gusing\u{1B}[28Gthis\u{1B}[33GMCP\u{1B}[37Gserver\u{1B}[39m\n\n\n\n\u{1B}[3G\u{1B}[38;2;153;153;153menter\u{1B}[9Gto\u{1B}[12Gconfirm\u{1B}[20G·\u{1B}[22Gesc\u{1B}[26Gto\u{1B}[29Greject\u{1B}[39m\n\n\u{1B}[2C\u{1B}[3A"
        let p = try #require(BackgroundPrompt.parse(logs: logs))
        #expect(p.title == "New MCP server found in this project: ado")
        #expect(p.detail.hasPrefix("MCP servers may execute code"))
        #expect(p.options == ["Use this MCP server", "Use this and all future MCP servers in this project", "Continue without using this MCP server"])
        #expect(p.selected == 2)
        #expect(p.keys(for: 0) == ["up", "up", "enter"])
    }

    @Test func aPermissionPromptDropsTheNumbers() throws {
        let logs = "──────\n\u{1B}[3GBash command\n\u{1B}[5Gxcodebuild test\n\u{1B}[3GDo you want to proceed?\n\u{1B}[3G❯ 1. Yes\n\u{1B}[5G2. Yes, and don't ask again\n\u{1B}[5G3. No\n\u{1B}[3GEsc to cancel"
        let p = try #require(BackgroundPrompt.parse(logs: logs))
        #expect(p.options == ["Yes", "Yes, and don't ask again", "No"])
        #expect(p.title == "Bash command" && p.detail == "xcodebuild test\nDo you want to proceed?")
        #expect(BackgroundPrompt.parse(logs: "just output\n") == nil)
    }

    private func use(_ id: String, _ name: String, _ input: String, at: String) -> String {
        #"{"type":"assistant","timestamp":"\#(at)","message":{"content":[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":\#(input)}]}}"#
    }
    private func result(_ id: String) -> String {
        #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"ok"}]}}"#
    }

    @Test func aRequestCopyOfAnAnsweredCallIsNotAPrompt() throws {
        // Claude Code 2.1.347 writes `api-request-blob` records that repeat the request's last turn; the call's
        // result lies before the part of the transcript MindWheel reads.
        let blob = #"{"type":"api-request-blob","sessionId":"s","hash":"h","message":{"role":"assistant","content":[{"type":"tool_use","id":"a","name":"Bash","input":{"command":"grep x"}}]}}"#
        #expect(BackgroundPending.prompt(transcripts: [[blob]]) == nil)
        #expect(BackgroundActivity.now(main: [blob], helpers: []).working == false)
    }

    @Test func aPendingCommandIsAPermissionWithAllowAndDontAllow() throws {
        let main = [use("a", "Bash", #"{"command":"ls"}"#, at: "2026-12-12T08:00:00Z"), result("a"),
                    use("b", "Bash", #"{"command":"rm -rf build","description":"Clean the build"}"#, at: "2026-12-12T08:01:00Z")]
        let p = try #require(BackgroundPending.prompt(transcripts: [main]))
        #expect(p.title == "Allow it to run a command?")
        #expect(p.detail == "rm -rf build\nClean the build")
        #expect(p.options == ["Allow", "Don’t allow"] && p.isPermission)
        #expect(p.keys(for: 0) == ["enter"] && p.keys(for: 1) == ["esc"])
    }

    @Test func theNewestPendingCallAcrossSubagentsWins() throws {
        let main = [use("a", "Agent", #"{"prompt":"x"}"#, at: "2026-12-12T08:00:00Z")]
        let sub = [use("s", "mcp__claude_ai_Figma__download_assets", #"{"nodeId":"82:4430"}"#, at: "2026-12-12T08:02:00Z")]
        let p = try #require(BackgroundPending.prompt(transcripts: [main, sub]))
        #expect(p.title == "Allow it to use download_assets from claude_ai_Figma?")
        #expect(p.detail == #"{"nodeId":"82:4430"}"#)
    }

    @Test func aQuestionGivesItsChoices() throws {
        let q = #"{"questions":[{"question":"Which art?","header":"Art","multiSelect":false,"options":[{"label":"Old"},{"label":"New"}]}]}"#
        let p = try #require(BackgroundPending.prompt(transcripts: [[use("q", "AskUserQuestion", q, at: "2026-12-12T08:00:00Z")]]))
        #expect(p.title == "Which art?" && p.options == ["Old", "New"] && !p.isPermission)
        #expect(p.keys(for: 1) == ["down", "enter"])
    }

    @Test func nothingPendingMeansItWaitsForAReply() {
        let main = [use("a", "Bash", #"{"command":"ls"}"#, at: "2026-12-12T08:00:00Z"), result("a")]
        #expect(BackgroundPending.prompt(transcripts: [main]) == nil)
        #expect(BackgroundPending.prompt(transcripts: []) == nil)
    }
}

struct BackgroundRecoveryTests {
    @Test func aSessionsEarlierCommandsFindItsBackgroundSessionsAgain() throws {
        let sp = try #require(BackgroundSpawn.fromCommands([
            "Bash\tStart\tcd /w && claude --bg -n twin-ios-400123 --permission-mode=auto -- \"go\"",
            "Bash\tWake\tclaude --bg --resume 03c08e5d-8739 -- \"$(cat m)\"",
            "Bash\tList\tls",
        ], lead: "L"))
        #expect(sp.names == ["twin-ios-400123"] && sp.resumes == ["03c08e5d-8739"] && sp.anyTime)
        let old = BackgroundSession(id: "x", sessionID: "y", cwd: "", name: "twin-ios-400123", state: "", startedAt: .distantPast)
        let other = BackgroundSession(id: "z", sessionID: "w", cwd: "", name: "unrelated", state: "", startedAt: .distantPast)
        #expect(BackgroundSpawn.adopt([sp], sessions: [old, other], known: []).map(\.session.id) == ["x"])
        #expect(BackgroundSpawn.fromCommands(["Bash\tx\tgit status"], lead: "L") == nil)
    }
}

struct BackgroundActivityTests {
    private func use(_ id: String, _ name: String, _ input: String) -> String {
        #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":\#(input)}]}}"#
    }
    private func result(_ id: String) -> String {
        #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"ok"}]}}"#
    }

    @Test func aRunningCallIsWhatItDoes() {
        let main = [use("a", "Read", #"{"file_path":"/x/Login.kt"}"#), result("a"), use("b", "Bash", #"{"command":"./gradlew test\nmore"}"#)]
        let now = BackgroundActivity.now(main: main, helpers: [])
        #expect(now.working && now.line == "Running ./gradlew test")
    }

    @Test func aHelperStartedInTheBackgroundKeepsItWorkingAfterItsTurn() {
        let main = [use("p", "Agent", #"{"description":"Android plan","run_in_background":true}"#), result("p")]
        let at = Date()
        let helper = BackgroundActivity.Helper(description: "Android plan", toolUseID: "p",
                                               lines: [use("h1", "Read", #"{"file_path":"/x/PlanScreen.kt"}"#), result("h1"),
                                                       use("h2", "Grep", #"{"pattern":"isOnline"}"#)],
                                               modified: at.addingTimeInterval(-20))
        let now = BackgroundActivity.now(main: main, helpers: [helper], at: at)
        #expect(now.working && now.line == "Helper “Android plan”: Searching for “isOnline”")
        var old = helper
        old.lines.append(result("h2"))
        old.modified = at.addingTimeInterval(-600)
        #expect(!BackgroundActivity.now(main: main, helpers: [old], at: at).working)
    }

    @Test func aHelperItWaitsOnSaysWhatTheHelperDoes() {
        let main = [use("p", "Task", #"{"description":"Review"}"#)]
        let helper = BackgroundActivity.Helper(description: "Review", toolUseID: "p",
                                               lines: [use("h", "Edit", #"{"file_path":"/x/A.swift"}"#)], modified: .distantPast)
        #expect(BackgroundActivity.now(main: main, helpers: [helper]).line == "Helper “Review”: Editing A.swift")
        let none = BackgroundActivity.now(main: [], helpers: [])
        #expect(!none.working && none.line == nil)
    }
}

struct BackgroundDoneTests {
    @Test func doneWithAProcessIsIdleAndWithoutOneNotRunning() {
        let json = #"""
        [{"kind":"background","id":"a","sessionId":"a-1","name":"twin-android","state":"done","status":"idle","pid":57392},
         {"kind":"background","id":"b","sessionId":"b-1","name":"old","state":"done"},
         {"kind":"background","id":"c","sessionId":"c-1","name":"parked","state":"blocked"}]
        """#
        let list = BackgroundSession.parse(Data(json.utf8))
        #expect(list.map { BackgroundSession.crewState($0.state) } == [.idle, .stopped, .stopped])
    }
}

struct SessionAutonomyTests {
    @Test func sessionsRunInAutoModeUnlessTurnedOff() throws {
        let d = try #require(UserDefaults(suiteName: "autonomy-\(UUID().uuidString)"))
        #expect(SessionAutonomy.permissionMode(d) == "auto")
        d.set(false, forKey: SessionAutonomy.key)
        #expect(SessionAutonomy.permissionMode(d) == nil)
        var launch = ClaudeLaunch(executable: URL(fileURLWithPath: "/bin/claude"), pluginRoot: "/p", systemPrompt: "x",
                                  sessionID: "s", workingDirectory: URL(fileURLWithPath: "/tmp"))
        #expect(!launch.arguments.contains("--permission-mode"))
        launch.permissionMode = "auto"
        #expect(launch.arguments.suffix(2) == ["--permission-mode", "auto"])
    }
}

struct UndeliveredMessageTests {
    private func send(_ id: String, _ to: String, _ text: String) -> String {
        #"{"type":"assistant","timestamp":"2026-12-12T11:44:31.000Z","message":{"content":[{"type":"tool_use","id":"\#(id)","name":"SendMessage","input":{"to":"\#(to)","summary":"Report","message":"\#(text)"}}]}}"#
    }
    private func result(_ id: String, ok: Bool) -> String {
        let inner = ok ? #"{\"success\":true,\"message\":\"sent\"}"# : #"{\"success\":false,\"message\":\"No agent named 'lead-23' is reachable.\"}"#
        return #"{"type":"user","message":{"content":[{"type":"tool_use_id_placeholder"},{"type":"tool_result","tool_use_id":"\#(id)","content":[{"type":"text","text":"\#(inner)"}]}]}}"#
    }

    @Test func itsLatestMessageThatNobodyGotIsFound() {
        let lines = [send("a", "lead-e2", "seq 4"), result("a", ok: false), send("b", "lead-23", "seq 4 again"), result("b", ok: true),
                     send("c", "lead-23", "TWIN-REPORT seq 8"), result("c", ok: false)]
        let m = UndeliveredMessage.last(in: lines)
        #expect(m?.toolUseID == "c" && m?.message == "TWIN-REPORT seq 8" && m?.to == "lead-23")
        #expect(UndeliveredMessage.last(in: Array(lines.prefix(4))) == nil)
    }
}

import Foundation
import KBCore
import Testing
@testable import KBEngine

/// Build mode in the engine: sessions and their crew, the factory loop over a fake tracker, and the remote methods.
/// No Claude Code here: `claude` isn't found, so a message to a session fails to start it and the session waits.
@MainActor
@Suite struct BuildEngineTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("kb-build-\(UUID().uuidString)")
    let defaults = UserDefaults(suiteName: "kb-build-\(UUID().uuidString)")!

    func write(_ path: String, _ text: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func makeEngine() throws -> MindWheelEngine {
        try write("kb.json", #"{"version": 1, "projects": [{"id": "alpha", "title": "Alpha", "paths": []}, {"id": "beta", "title": "Beta"}]}"#)
        try write("projects/alpha/facts/one.md", "---\ntitle: One\n---\nFirst.\n")
        defaults.set("Me", forKey: "myName")
        let platform = EnginePlatform(name: "Windows", machineWord: "PC", secrets: MemorySecretStore(), transport: FakeTransport(),
                                      defaults: defaults, pluginRoot: { "/nonexistent" })
        let engine = MindWheelEngine(rootPath: root.path, platform: platform, remoteFolder: root.appendingPathComponent("remote"))
        engine.isolate(in: root.appendingPathComponent("data"))
        engine.reload()
        return engine
    }

    var crew: URL { root.appendingPathComponent("data/crew") }

    func order(_ json: String, _ n: Int) throws {
        let dir = crew.appendingPathComponent("orders")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try json.write(to: dir.appendingPathComponent(String(format: "%04d.json", n)), atomically: true, encoding: .utf8)
    }

    @Test func kbNewOutputGivesTheIDOnEitherLayout() {
        #expect(MindWheelEngine.newEntryID("alpha/facts/x\n/Users/me/kb/projects/alpha/facts/x.md\n") == "alpha/facts/x")
        #expect(MindWheelEngine.newEntryID("alpha/facts/x /Users/me/kb/x.md") == "alpha/facts/x")
        #expect(MindWheelEngine.newEntryID("") == "")
    }

    @Test func everythingTheEngineStartsKeepsJavaOutOfTheDockAndGradleDaemonsShortLived() throws {
        let engine = try makeEngine()
        engine.shell = LoginShell.Resolved(environment: ["PATH": "/usr/bin", "GRADLE_OPTS": "-Xmx64m"], claude: nil, python3: nil)
        for env in [engine.claudeEnvironment(), engine.cli.environment, engine.tests.environment] {
            #expect(env["GRADLE_OPTS"] == "-Xmx64m " + ChildEnvironment.gradleIdle)
            #expect(env["JAVA_TOOL_OPTIONS"] == (ChildEnvironment.hasDock ? ChildEnvironment.javaOutOfDock : nil))
        }
    }

    @Test func newSessionsAreSavedShownAndReportWhenClaudeIsMissing() throws {
        let engine = try makeEngine()
        var shown: [String] = []
        var reported: [(String, Bool)] = []
        engine.sessions.onShow = { shown.append($0.id) }
        engine.onReport = { reported.append(($0, $1)) }
        let s = engine.sessions.newSession(title: "Try it", message: "Hello", space: .build)
        #expect(s.project == "alpha")
        #expect(shown == [s.id])
        #expect(reported.last?.1 == true)
        #expect(s.chat.items.isEmpty)
        let overseer = engine.sessions.ensureOverseer(scope: nil)
        #expect(overseer.project == nil && overseer.workingDirectory.standardizedFileURL == root.standardizedFileURL)
        engine.sessions.flush()
        let saved = SessionStore.load(from: engine.sessions.storeURL)
        #expect(saved.map(\.id) == [overseer.id])
    }

    @Test func aKeptQuestionMovesToTheWorkOfTheSpaceChosen() throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let s = hub.newSession(title: "Ask", about: SessionRecord.assistantAbout, show: false, space: .plan, ask: true)
        #expect(hub.filingGuess(s) == .plan)
        s.chat.items.append(.init(role: .user, text: "Why does the login test fail on my branch?"))
        #expect(hub.filingGuess(s) == .build)
        hub.file(s, in: .build)
        #expect(!s.ask && s.space == .build && !s.isAssistant)
    }

    @Test func sessionsWhoseFolderWasDeletedAreArchivedOrAskToBe() throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let lead = hub.newSession(title: "Lead", role: .lead, show: false, space: .build)
        let member = hub.newSession(title: "Twin", role: .member, parentID: lead.id, show: false, space: .build,
                                    workingDirectory: root.appendingPathComponent("repo/.worktrees/one"))
        let solo = hub.newSession(title: "Solo", role: .solo, show: false, space: .build,
                                  workingDirectory: root.appendingPathComponent("repo/.worktrees/two"))
        let unmounted = hub.newSession(title: "Away", role: .solo, show: false, space: .build,
                                       workingDirectory: URL(fileURLWithPath: "/Volumes/NotThere/work"))
        let parent = root.appendingPathComponent("repo/.worktrees").path
        hub.noteGoneFolders(now: Date()) { $0 == parent || $0 == lead.workingDirectory.standardizedFileURL.path }
        #expect(member.archived == true && member.folderGone)
        #expect(lead.archived == nil && !lead.folderGone)
        #expect(solo.folderGone && solo.archived == nil && hub.isWorkDone(solo))
        #expect(hub.doneReason(solo) == "Its folder “two” was deleted outside MindWheel.")
        #expect(!unmounted.folderGone)
        #expect(FolderGone.leadNote(["Twin"]).hasPrefix("“Twin” was cleaned up outside MindWheel"))
    }

    @Test func eachProjectHasItsOwnOverview() throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        engine.scope = nil
        let all = hub.ensureOverseer()
        #expect(all.project == nil)
        engine.scope = "alpha"
        let alpha = hub.ensureOverseer()
        #expect(alpha !== all && alpha.project == "alpha" && hub.overseer === alpha)
        let a = hub.newSession(title: "A", project: "alpha", role: .lead, show: false, space: .build)
        let b = hub.newSession(title: "B", project: "beta", role: .lead, show: false, space: .build)
        #expect(hub.covers(alpha, a) && !hub.covers(alpha, b) && hub.covers(all, b))
        #expect(hub.overseer(of: a) === alpha && hub.overseer(of: b) === all)
        #expect(hub.ensureOverseer(for: b).project == "beta")
        engine.scope = nil
        #expect(hub.overseer === all)
        let listed = engine.sessionItems(scope: "alpha", archived: false).filter { $0["role"]?.string == "overseer" }
        #expect(listed.map { $0["id"]?.string } == [alpha.id])
    }

    @Test func backgroundSessionsASkillStartsShowUnderTheSessionThatStartedThem() throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        hub.claudeProjects = root.appendingPathComponent("claude-projects")
        let lead = hub.newSession(title: "Overwatch", show: false, space: .build)
        try order(#"{"kind": "background", "from": "\#(lead.id)", "names": ["twin-*-400123"]}"#, 1)
        hub.processOrders()
        try write("claude-projects/-x/bg-ios.jsonl", [
            #"{"type":"user","message":{"role":"user","content":"Review the plan"},"timestamp":"2026-12-11T16:00:00.000Z"}"#,
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"Reviewed."},{"type":"tool_use","name":"Bash","input":{"command":"ls","description":"List"}}]}}"#,
        ].joined(separator: "\n") + "\n")
        let now = Date()
        hub.update(with: [
            BackgroundSession(id: "a1", sessionID: "bg-ios", cwd: "/tmp", name: "twin-ios-400123", state: "working", startedAt: now),
            BackgroundSession(id: "b2", sessionID: "other", cwd: "/tmp", name: "something else", state: "working", startedAt: now),
        ])
        let members = hub.members(of: lead)
        #expect(members.map(\.title) == ["twin-ios-400123"])
        #expect(lead.role == .lead)
        let m = try #require(members.first)
        #expect(m.crewState == .working)
        #expect(m.chat.items.map(\.role) == [.user, .assistant, .tool])
        hub.send("Hello\nthere", in: m)
        #expect(m.chat.items.last?.role == .user && m.chat.items.last?.text == "Hello\nthere")
        // Its transcript brings the message back once Claude Code has it: shown once, not twice.
        let file = root.appendingPathComponent("claude-projects/-x/bg-ios.jsonl")
        let h = try FileHandle(forWritingTo: file)
        h.seekToEndOfFile()
        h.write(Data((#"{"type":"user","message":{"role":"user","content":"Hello\nthere"},"timestamp":"2026-12-11T16:01:00.000Z"}"# + "\n"
                      + #"{"type":"assistant","message":{"content":[{"type":"text","text":"Hi."}]}}"# + "\n").utf8))
        try h.close()
        hub.readTranscript(m)
        #expect(m.chat.items.filter { $0.role == .user }.map(\.text) == ["Review the plan", "Hello\nthere"])
        #expect(m.chat.items.last?.text == "Hi.")
        // Claude Code says blocked when its turn has ended too: with nothing waiting in it, it doesn't need the user.
        let ios = BackgroundSession(id: "a1", sessionID: "bg-ios", cwd: "/tmp", name: "twin-ios-400123", state: "blocked", startedAt: now)
        hub.update(with: [ios])
        #expect(m.crewState == .idle && m.backgroundPrompt == nil)
        // A helper it waits on runs a build: that call has no result yet, but nothing asks; it is working.
        try write("claude-projects/-x/bg-ios/subagents/agent-1.jsonl",
                  #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"h1","name":"Bash","input":{"command":"./gradlew test","description":"Run the tests"}}]}}"# + "\n")
        try write("claude-projects/-x/bg-ios/subagents/agent-1.meta.json", #"{"description":"Step 4","toolUseId":"x"}"#)
        hub.update(with: [ios])
        #expect(m.crewState == .working && m.backgroundPrompt == nil)
        #expect(m.backgroundActivity == "Helper “Step 4”: Run the tests")
        try FileManager.default.removeItem(at: root.appendingPathComponent("claude-projects/-x/bg-ios"))
        // A tool call waiting in its transcript is a permission it asks for.
        let h2 = try FileHandle(forWritingTo: file)
        h2.seekToEndOfFile()
        h2.write(Data((#"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t9","name":"Bash","input":{"command":"rm -rf build"}}]}}"# + "\n").utf8))
        try h2.close()
        hub.update(with: [ios])
        #expect(m.crewState == .blocked && m.backgroundPrompt?.isPermission == true)
        #expect(m.backgroundPrompt?.detail == "rm -rf build")
        hub.update(with: [])
        #expect(m.crewState == .stopped)
        #expect(m.record.background == BackgroundRun(id: "a1", name: "twin-ios-400123"))
        hub.save()
        hub.flush()
        #expect(SessionStore.load(from: hub.storeURL).contains { $0.background?.id == "a1" && $0.parentID == lead.id })

        let old = BackgroundSession(id: "c3", sessionID: "c3c3c3c3-0000", cwd: "/tmp", name: "twin-old", state: "blocked",
                                    startedAt: now.addingTimeInterval(-7_200))
        try order(#"{"kind": "background", "from": "\#(lead.id)", "resumes": ["c3c3c3c3-0000"]}"#, 2)
        hub.processOrders()
        hub.update(with: [old])
        #expect(hub.members(of: lead).map(\.title).contains("twin-old"))
    }

    @Test func aSessionAsksToTrustFoldersAndTheUsersYesWritesClaudeCodesSetting() throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        hub.trustConfig = root.appendingPathComponent("claude.json")
        try write("claude.json", #"{"numStartups": 3, "projects": {"/r/android": {"hasTrustDialogAccepted": true, "x": 1}}}"#)
        let s = hub.newSession(title: "Overwatch", show: false, space: .build)
        try order(#"{"kind": "trust", "from": "\#(s.id)", "folders": ["/r/ios", "/r/android/sub"], "why": "twin run"}"#, 1)
        hub.processOrders()
        #expect(s.trustAsk == TrustAsk(folders: ["/r/ios", "/r/android/sub"], why: "twin run"))
        #expect(s.crewState == .waiting)
        try hub.answerTrust(s, trust: true)
        #expect(s.trustAsk == nil)
        #expect(ClaudeTrust.isTrusted("/r/ios", config: hub.trustConfig))
        #expect(!ClaudeTrust.isTrusted("/r/ios/worktree", config: hub.trustConfig))
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: hub.trustConfig)) as? [String: Any]
        #expect(saved?["numStartups"] as? Int == 3)
        #expect((saved?["projects"] as? [String: Any])?["/r/android"] as? [String: AnyHashable] == ["hasTrustDialogAccepted": true, "x": 1])
    }

    @Test func moreWorkOnTheSameItemGoesUnderItsLead() throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let first = hub.newSession(title: "#7 Do it", about: "wi:7", show: false, space: .build)
        let second = hub.newSession(title: "#7 tests", about: "wi:7", show: false, space: .build)
        #expect(first.role == .lead)
        #expect(second.role == .member)
        #expect(second.parentID == first.id)
        #expect(hub.members(of: first).map(\.id) == [second.id])
        #expect(first.pendingSetup?.contains("You now lead this work") == true)
        hub.setArchived(first, true)
        #expect(hub.isArchived(second))
        #expect(hub.archivedBuildSessions.map(\.id) == [first.id])
        hub.detach(second)
        #expect(second.role == .solo && second.parentID == nil)
    }

    @Test func openingAWorkItemSendsNothingAndReusesItsSession() throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let item = MyWork.Item(id: 9, type: "pbi", title: "Do it", state: "New", sprint: "", project: "alpha", url: "",
                               stage: .notStarted, prs: [])
        let s = hub.openItem(item, show: false)
        #expect(s.about == "wi:9" && s.space == .build && s.project == "alpha" && s.title == "#9 Do it")
        #expect(s.chat.items.isEmpty && !s.chat.isBusy)
        #expect(hub.openItem(item, show: false).id == s.id)
    }

    @Test func aProjectWithItsOwnWaysToStartAsksHowFirst() throws {
        let engine = try makeEngine()
        let item = MyWork.Item(id: 4, type: "pbi", title: "Debug row", state: "New", project: "alpha", stage: .notStarted)
        #expect(engine.sessions.defaultPace(item) == .guided)
        try write(".claude/skills/overwatch/SKILL.md", "---\nname: overwatch\ndescription: Plan a task and start the platform sessions\n---\nBody\n")
        #expect(engine.sessions.defaultPace(item) == .ask)
        try write(".claude/skills/implement/SKILL.md", "---\nname: implement\n---\n")
        #expect(engine.sessions.defaultPace(item) == .guided)
    }

    @Test func crewOrdersStartArchiveAndWriteTheState() throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let lead = hub.newSession(title: "Feature", show: false, space: .build)
        try order(#"{"kind": "start", "title": "Part A", "parent": "\#(lead.id)", "text": "Do A", "from": "\#(lead.id)"}"#, 1)
        hub.tick()
        let member = try #require(hub.list.first { $0.title == "Part A" })
        #expect(lead.role == .lead)
        #expect(lead.pendingSetup?.contains("You now lead this work") == true)
        #expect(member.role == .member && member.parentID == lead.id && member.space == .build)
        let state = try JSONDecoder().decode(CrewState.self, from: Data(contentsOf: crew.appendingPathComponent("state.json")))
        #expect(Set(state.sessions.map(\.id)) == [lead.id, member.id])
        try order(#"{"kind": "archive", "to": "\#(lead.id)"}"#, 2)
        hub.tick()
        #expect(lead.archived == true && member.archived == true)
        #expect(hub.topLevelBuildSessions.isEmpty)
    }

    @Test func leadsGetTheirSetUpAndStrategiesMoveSessionsToBuild() throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let s = hub.startLead(NewLeadRequest(title: "Big job", project: "alpha", helpers: .fixed, helperCount: 2))
        #expect(s.role == .lead)
        #expect(s.pendingSetup?.contains("exactly 2 sessions") == true)
        let plan = hub.newSession(title: "Thinking", show: false, space: .plan)
        var st = Strategy(slug: "crew", title: "Crew")
        st.spawns = true
        var reported: [String] = []
        engine.onReport = { text, _ in reported.append(text) }
        hub.applyStrategy(st, to: plan)
        #expect(plan.role == .lead && plan.space == .build && plan.strategy == "crew")
        #expect(reported.contains { $0.contains("moved to Build") })
        #expect(SessionHub.allowPattern("Bash(npm run build)") == "Bash(npm:*)")
    }

    @Test func allowingARefusalKeepsAnOpenQuestionAndSaysNothingForTheUser() throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let s = hub.newSession(title: "Refine", show: false, space: .plan)
        s.chat.items.append(.init(role: .assistant, text: "**Refine the PBIs now?**\n\n```choices\nYes\nNo\n```"))
        s.chat.noteDenied(["Bash(git log --oneline)"])
        #expect(s.crewState == .blocked)
        hub.allowDenied(in: s)
        #expect(s.extraTools.contains("Bash(git:*)"))
        #expect(s.chat.denials.isEmpty)
        #expect(!s.chat.items.contains { $0.role == .user })
        #expect(s.openQuestion != nil && s.waitingChoices != nil)
        #expect(s.crewState == .waiting)
        #expect(s.allowedNote?.contains("Bash(git:*)") == true)
        #expect(s.chat.items.last?.text == "Allowed git commands for this session.")
        #expect(SessionHub.allowedLabel(["Bash(git:*)", "WebFetch"]) == "git commands and WebFetch")
    }

    @Test func alwaysAllowingARefusalAllowsItInEverySession() throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let s = hub.newSession(title: "Refine", show: false, space: .plan)
        s.chat.items.append(.init(role: .assistant, text: "**Go on?**\n\n```choices\nYes\nNo\n```"))
        s.chat.noteDenied(["Bash(cd /tmp && ls)"])
        hub.alwaysAllowDenied(in: s)
        #expect(hub.alwaysAllowed == ["Bash(cd:*)"])
        #expect(s.extraTools.contains("Bash(cd:*)") && s.chat.denials.isEmpty)
        hub.setAlwaysAllowed([])
        #expect(hub.alwaysAllowed.isEmpty)
    }

    @Test func aQuestionStaysAnswerableWhenClaudeGoesOnByItself() throws {
        let engine = try makeEngine()
        let s = engine.sessions.newSession(title: "Twins", show: false, space: .build)
        s.chat.items.append(.init(role: .user, text: "Start these"))
        let q = ClaudeChat.Item(role: .assistant, text: "**How should I get the worktree?**\n\n```choices\nPull main (Recommended)\nStop here\n```")
        s.chat.items.append(q)
        #expect(s.waitingChoices?.itemID == q.id && s.crewState == .waiting)
        // A helper of its own reported back: Claude went on without anyone writing to it.
        s.chat.items.append(.init(role: .assistant, text: "Both apps are read. Writing plan.md while your answer is pending."))
        s.chat.items.append(.init(role: .tool, text: "Write\tplan.md"))
        #expect(s.openQuestion?.id == q.id)
        #expect(s.waitingChoices?.options == ["Pull main (Recommended)", "Stop here"])
        #expect(s.crewState == .waiting)
        guard case .object(let o) = engine.sessionJSON(s) else { Issue.record("not an object"); return }
        #expect(o["asking"]?.int == 1)
        #expect(o["waitsFor"]?.string == "Asks: How should I get the worktree?")
        // A later question replaces it; an answer ends it.
        let again = ClaudeChat.Item(role: .assistant, text: "Plan review waits.\n\n```choices\nPull main\nStop here\n```")
        s.chat.items.append(again)
        #expect(s.openQuestion?.id == again.id)
        s.chat.items.append(.init(role: .user, text: "Stop here"))
        #expect(s.openQuestion == nil && s.waitingChoices == nil && !s.questionLeftBehind)
    }

    @Test func theLastReplyLineFollowsEveryChangeOfTheConversation() throws {
        let engine = try makeEngine()
        let s = engine.sessions.newSession(title: "Job", show: false, space: .build)
        #expect(s.lastReply == "")
        s.chat.items.append(.init(role: .assistant, text: "First **reply**."))
        #expect(s.lastReply == "First reply.")
        s.chat.items[s.chat.items.count - 1].text = "Changed `reply`."
        #expect(s.lastReply == "Changed reply.")
        s.chat.items.append(.init(role: .user, text: "Thanks"))
        #expect(s.lastReply == "Changed reply.")
    }

    @Test func progressIsLookedAtOnlyAfterSomethingNewWasSaid() throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let s = hub.newSession(title: "Job", show: false, space: .build)
        s.keeping = .saved
        s.chat.items.append(.init(role: .user, text: "/twin-overwatch go"))
        s.chat.items.append(.init(role: .assistant, text: "Reading the PBI."))
        #expect(hub.progressCandidate() == nil, "one reply isn't enough to go on")
        s.chat.items.append(.init(role: .assistant, text: "Writing plan.md."))
        #expect(hub.progressCandidate() === s)
        s.progressSeen = s.chat.items.count
        #expect(hub.progressCandidate() == nil, "nothing new since")
        s.chat.items.append(.init(role: .assistant, text: "Starting the sessions."))
        s.progressAt = Date()
        #expect(hub.progressCandidate() == nil, "looked at less than half a minute ago")
        s.progressAt = .distantPast
        s.progress = SessionProgress(steps: ["Plan", "Build"], current: 1, now: "Done", done: true)
        #expect(hub.progressCandidate() == nil, "finished and not working")
        s.progress?.done = false
        #expect(hub.progressCandidate() === s)
        guard case .object(let o) = engine.sessionJSON(s), case .object(let p)? = o["progress"] else { Issue.record("no progress"); return }
        #expect(p["current"]?.int == 1 && p["steps"]?.array?.count == 2)
    }

    @Test func aSessionCutOffByTheNetworkSaysSoAndCanCarryOn() throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let s = hub.newSession(title: "Job", show: false, space: .build)
        s.connectionLostAt = Date()
        guard case .object(let o) = engine.sessionJSON(s) else { Issue.record("not an object"); return }
        #expect(o["connectionLost"]?.bool == true && o["canRetry"]?.bool == true)
        hub.resumeAfterDrop(s)
        #expect(s.connectionLostAt == nil)
    }

    @Test func remoteMethodsListSessionsWithLinkedOnesAndArchive() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let build = hub.newSession(title: "Build one", show: false, space: .build)
        let plan = hub.newSession(title: "Plan one", show: false, space: .plan)
        var linkedArchived = false
        hub.linkedItems = { _ in
            [SessionHub.LinkedItem(updated: Date(), archived: linkedArchived,
                                   json: ["id": "link:ask:alpha", "space": "plan", "title": "Ask: what?", "needsYou": false])]
        }
        hub.archiveLinked = { id, on in
            guard id == "link:ask:alpha" else { return false }
            linkedArchived = on
            return true
        }
        let c = RemoteClient(FakeConnection())
        let list = try await engine.call("sessions.list", ["scope": "alpha"], from: c)
        let ids = Set(list["sessions"]?.array?.compactMap { $0["id"]?.string } ?? [])
        #expect(ids == [build.id, plan.id, "link:ask:alpha"])
        _ = try await engine.call("session.archive", ["id": "link:ask:alpha", "archived": true], from: c)
        _ = try await engine.call("session.archive", ["id": .string(plan.id), "archived": true], from: c)
        let after = try await engine.call("sessions.list", [:], from: c)
        #expect(after["sessions"]?.array?.compactMap { $0["id"]?.string } == [build.id])
        let got = try await engine.call("session.get", ["id": .string(build.id)], from: c)
        #expect(got["session"]?["space"]?.string == "build")
        #expect(got["denials"]?.array?.isEmpty == true)
        await #expect(throws: RemoteError.self) { _ = try await engine.call("session.get", ["id": "nope"], from: c) }
        let structure = engine.buildStructureExtras(scope: "alpha")
        #expect(structure.buildScopes.first?.count == 1)
        let asked = try await engine.call("session.new", ["space": "plan", "scope": "alpha", "message": "Hi", "assistant": true, "spoken": true], from: c)
        #expect(hub.session(asked["id"]?.string)?.isAssistant == true)
        let built = try await engine.call("session.new", ["space": "build", "scope": "alpha", "assistant": true], from: c)
        #expect(hub.session(built["id"]?.string)?.isAssistant == false)
        #expect(hub.session(built["id"]?.string)?.space == .build)
        _ = try await engine.call("session.send", ["id": .string(build.id), "text": "Hello", "spoken": true], from: c)
        let stopped = try await engine.call("session.stop", ["id": .string(build.id)], from: c)
        #expect(stopped["stopped"]?.bool == true)
        #expect(hub.session(build.id)?.chat.isBusy == false)
        await #expect(throws: RemoteError.self) { _ = try await engine.call("session.stop", ["id": "nope"], from: c) }
        for method in ["session.send", "session.dismissQuestion", "session.archiveAnswer", "session.cancelMessage"] {
            do {
                _ = try await engine.call(method, ["id": "nope", "text": "Hi", "archive": true], from: c)
                Issue.record("\(method) answered for a session the Mac doesn't have")
            } catch let e as RemoteError {
                #expect(e.code == "not_found", "\(method)")
            }
        }
        let items = try await engine.call("tracker.items", ["scope": "alpha"], from: c)
        #expect(items["items"]?.array?.isEmpty == true)
    }

    // MARK: The factory

    func factoryEngine(items: [TrackerBacklog.Item], parallel: Int = 1) throws -> (MindWheelEngine, String) {
        let engine = try makeEngine()
        engine.tracker.backlog = TrackerBacklog(me: "Me", items: items)
        engine.tracker.backlogFetched = Date()
        var rules = FactoryRules()
        rules.scopes = ["alpha"]
        rules.maxParallel = parallel
        let id = engine.factories.save(id: nil, name: "Line", rules: rules)
        #expect(rules.problems.isEmpty)
        let i = try #require(engine.factories.list.firstIndex { $0.id == id })
        engine.factories.list[i].run = FactoryRun(endsAt: nil)
        return (engine, id)
    }

    func tick(_ engine: MindWheelEngine) {
        engine.factories.lastTick = .distantPast
        engine.factories.tick()
    }

    @Test func theFactoryPicksMyItemsOneAtATimeAndFollowsThem() throws {
        let (engine, id) = try factoryEngine(items: [
            TrackerBacklog.Item(id: 7, title: "Do it", scope: "alpha", assignee: "Me", mine: true),
            TrackerBacklog.Item(id: 8, title: "Elsewhere", scope: "beta", assignee: "Me", mine: true),
            TrackerBacklog.Item(id: 9, title: "Next", scope: "alpha", assignee: "Me", mine: true),
            TrackerBacklog.Item(id: 10, title: "Someone else's", scope: "alpha", assignee: "Ann"),
        ])
        tick(engine)
        var run = try #require(engine.factories.factory(id)?.run)
        #expect(run.tasks.map(\.workItem) == [7])
        let s = try #require(engine.sessions.session(run.tasks[0].sessionID))
        #expect(s.about == "wi:7" && s.space == .build && s.title == "#7 Do it")
        tick(engine)
        #expect(engine.factories.factory(id)?.run?.tasks.count == 1)

        var checkpoints: [String?] = []
        engine.factories.onCheckpoint = { _, c in checkpoints.append(c) }
        engine.sessions.execute(.factoryAsk(from: s.id, text: "Which database?", options: ["A", "B"], checkpoint: "before-pr"))
        #expect(engine.factories.questionCount == 1)
        #expect(checkpoints == ["before-pr"])
        let q = try #require(engine.factories.allOpenQuestions().first)
        #expect(q.workItem == 7)
        engine.factories.answer(id, q.id, answer: "A")
        #expect(engine.factories.questionCount == 0)

        engine.sessions.delete(s)
        tick(engine)
        run = try #require(engine.factories.factory(id)?.run)
        #expect(run.tasks.first { $0.workItem == 7 }?.outcome == "Session deleted")
        #expect(run.tasks.map(\.workItem) == [7, 9])
    }

    @Test func aPauseOrAStopHoldsWhatTheFactoryTellsASessionAndPuttingAnItemBackStartsItAfresh() async throws {
        let (engine, id) = try factoryEngine(items: [TrackerBacklog.Item(id: 7, title: "Do it", scope: "alpha", assignee: "Me", mine: true)])
        tick(engine)
        var run = try #require(engine.factories.factory(id)?.run)
        let s = try #require(engine.sessions.session(run.tasks.first?.sessionID))

        #expect(engine.factories.pause(id) == 0)
        #expect(s.held && engine.factories.factory(id)?.run?.heldSessions == [s.id])
        try write("projects/alpha/facts/two.md", "---\ntitle: Two\n---\nSecond.\n")
        engine.reload()
        tick(engine)
        #expect(s.inbox.count == 1 && s.inbox.first?.text.contains("“Two”") == true)
        engine.factories.resume(id)
        #expect(!s.held && s.inbox.isEmpty && engine.factories.factory(id)?.run?.heldSessions == nil)

        engine.sessions.stop(s)
        try write("projects/alpha/facts/three.md", "---\ntitle: Three\n---\nThird.\n")
        engine.reload()
        tick(engine)
        #expect(s.held && s.inbox.count == 1)

        let outcome = await engine.actions.run("factory.item.requeue", ["factory": "Line", "all": true, "note": "Use PixelLab"], channel: .ui)
        guard case .done(let r) = outcome else { Issue.record("\(outcome)"); return }
        #expect(r.speech == "Put #7 back in Up next in Line; its session is archived, and the factory starts it again by its rules.")
        #expect(engine.sessions.isArchived(s))
        #expect(engine.factories.factory(id)?.run?.restarts?.first?.note == "Use PixelLab")
        tick(engine)
        run = try #require(engine.factories.factory(id)?.run)
        #expect(run.tasks.map(\.workItem) == [7] && run.tasks[0].sessionID != s.id)
        #expect(run.restarts == nil)

        guard case .confirm(let token, _) = await engine.actions.run("factory.item.requeue", ["factory": "Line", "work_items": "#7, 8"], channel: .voice) else {
            Issue.record("putting items back asks first"); return
        }
        guard case .done(let again) = await engine.actions.confirm(token, channel: .voice) else { Issue.record("confirmed"); return }
        #expect(again.speech.hasPrefix("Put #7 and #8 back in Up next in Line; their sessions are archived"))
    }

    @Test func theRequeueReplyNamesWhatIsLeftOpen() {
        var r = FactoryRequeue()
        r.items = [1, 2, 3]
        r.openPRs = [1: [12], 2: [], 3: [13, 14]]
        r.elsewhere = [3: "Jira"]
        r.busyElsewhere = [2]
        #expect(FactoryRequeueText.reply(r, factory: "Line", paused: true) == "Put #1, #2 and #3 back in Up next in Line; their sessions are archived, and the factory starts them again once you resume it. Pull requests still open: 12 for #1 and 13 and 14 for #3. Close them if the work starts over. #3 still shows as started in Jira. #2 has another session on it, so the factory leaves it until that session is archived.")
        #expect(FactoryRequeueText.reply(FactoryRequeue(), factory: "Line", state: .stopped).hasSuffix("archived. Start the factory to pick them up."))
    }

    @Test func aFactoryWhoseTimeIsUpStopsOnceNothingIsBusy() throws {
        let (engine, id) = try factoryEngine(items: [])
        let i = try #require(engine.factories.list.firstIndex { $0.id == id })
        engine.factories.list[i].run?.endsAt = Date().addingTimeInterval(-60)
        tick(engine)
        #expect(engine.factories.factory(id)?.run?.status == .stopped)
        let status = engine.factoryStatus()
        #expect(status.first?["status"]?.string == "stopped")
    }

    @Test func factoryEditorMethodsSaveAndDelete() async throws {
        let engine = try makeEngine()
        let c = RemoteClient(FakeConnection())
        let empty = try await engine.call("factory.config.get", [:], from: c)
        #expect(empty["name"]?.string == "Software Factory")
        await #expect(throws: RemoteError.self) {
            _ = try await engine.call("factory.config.save", ["name": "No scopes", "rules": ["scopes": []]], from: c)
        }
        let saved = try await engine.call("factory.config.save", ["name": "Line", "rules": ["scopes": ["alpha"]]], from: c)
        let id = try #require(saved["id"]?.string)
        #expect(engine.factories.factory(id)?.rules.scopes == ["alpha"])
        FactoryLoop.flushSaves()
        let stored = try Data(contentsOf: engine.factories.storeURL)
        #expect(Factory.decodeList(stored).map(\.id) == [id])
        var deleted: [String] = []
        engine.factories.onDeleted = { deleted.append($0) }
        _ = try await engine.call("factory.config.delete", ["id": .string(id)], from: c)
        #expect(engine.factories.list.isEmpty && deleted == [id])
        let outcome = await engine.actions.run("factories.status", [:], channel: .remote)
        #expect(outcome.text == "There are no factories yet.")
    }

    // MARK: Testing

    @Test func iPhoneBuildsNeedAMacAndSayWhyFromTheCheck() {
        let check = CompatibilityResult(checked: Date(), findings: [
            .init(title: "No Xcode", detail: "Windows has no Xcode.", canStill: "Run the unit tests.", cannot: "Build the iOS app."),
        ], fingerprint: "x")
        let why = TestRunner.unsupported(kind: .testflight, own: [], machine: "PC", compatibility: check)
        #expect(why?.contains("need a Mac") == true)
        #expect(why?.contains("Build the iOS app.") == true && why?.contains("Run the unit tests.") == true)
        #expect(TestRunner.unsupported(kind: .iosDevice, own: [.iosDevice], machine: "Mac", compatibility: nil) == nil)
        for kind in [DeliveryKind.apk, .url, .preview] {
            #expect(TestRunner.unsupported(kind: kind, own: [], machine: "PC", compatibility: nil) == nil)
        }
    }

    @Test func portableFactsReadAdbAndTailscale() {
        let devices = TestRunner.androidDevices("List of devices attached\nemulator-5554 device product:x model:Pixel_8 device:y\nR5CT unauthorized usb:1\n")
        #expect(devices.map(\.kind) == [.androidEmulator, .android])
        #expect(devices.first?.name == "Pixel_8" && devices.first?.booted == true && devices.last?.paired == false)
        var f = TestEnvironmentFacts()
        TestRunner.readTailscale(#"{"BackendState": "Running", "Self": {"DNSName": "pc.tail.ts.net.", "TailscaleIPs": ["100.1.2.3", "fd7a::1"]}, "CertDomains": ["pc.tail.ts.net"]}"#, into: &f)
        #expect(f.tailscaleRunning && f.tailscaleName == "pc.tail.ts.net" && f.tailscaleIP == "100.1.2.3" && f.tailscaleHTTPS)
    }

    @Test func testingMethodsAnswerOnTheEngineAndMarkIPhoneTargetsUnavailable() async throws {
        let engine = try makeEngine()
        var plan = ScopeTestPlan()
        var t = TestTarget(type: .ios, repo: root.path, path: "", title: "App")
        t.method = "testflight"
        plan.targets = [t]
        engine.tests.center.store["alpha"] = plan
        engine.tests.center.facts.gathered = Date()
        let c = RemoteClient(FakeConnection())
        let status = try await engine.call("test.status", ["scope": "alpha"], from: c)
        let target = try #require(status["targets"]?.array?.first)
        #expect(target["ready"]?.bool == false)
        #expect(target["unavailable"]?.string?.contains("need a Mac") == true)
        let delivered = await engine.tests.deliver(scope: "alpha", targetID: t.id)
        #expect(delivered?.state == .failed)
        #expect(delivered?.message?.contains("need a Mac") == true)
        await #expect(throws: RemoteError.self) { _ = try await engine.call("test.send", ["delivery": "nope"], from: c) }
        let cards = try await engine.call("review.list", [:], from: c)
        #expect(cards["cards"]?.array?.isEmpty == true, "review cards are gone; older phones get none")
    }

    /// A git command for the test's own repository, off the main actor so other tests' timing isn't held up.
    func sh(_ command: String, in dir: URL) async {
        let env = ProcessInfo.processInfo.environment.merging(
            ["GIT_AUTHOR_NAME": "T", "GIT_AUTHOR_EMAIL": "t@example.com", "GIT_COMMITTER_NAME": "T", "GIT_COMMITTER_EMAIL": "t@example.com"]) { $1 }
        let r = await TestShell.run(command, cwd: dir, environment: env, timeout: 60)
        #expect(r.code == 0, "\(command): \(r.output)")
    }

    @Test func theBoardSaysWhetherAnItemsCodeIsInMainYet() async throws {
        let git = root.appendingPathComponent("git")
        try FileManager.default.createDirectory(at: git, withIntermediateDirectories: true)
        await sh("git init -q --bare -b main origin.git && git clone -q origin.git repo 2>/dev/null; cd repo && git checkout -q -b main && echo a > a && git add a && git commit -qm one && git push -q -u origin main && git remote set-head origin main", in: git)
        let repo = git.appendingPathComponent("repo")
        let (engine, id) = try factoryEngine(items: [TrackerBacklog.Item(id: 7, title: "Do it", scope: "alpha", assignee: "Me", mine: true)])
        try write("kb.json", #"{"version": 1, "projects": [{"id": "alpha", "title": "Alpha", "paths": ["\#(repo.path)"]}]}"#)
        engine.reload()
        tick(engine)
        let s = try #require(engine.sessions.session(engine.factories.factory(id)?.run?.tasks.first?.sessionID))
        #expect(s.workingDirectory.standardizedFileURL.path == repo.standardizedFileURL.path)

        await sh("git worktree add -q -b feature/7-do-it ../repo-wt-7 && cd ../repo-wt-7 && echo b > b && git add b && git commit -qm two", in: repo)
        s.folders = [git.appendingPathComponent("repo-wt-7").path]
        await engine.factories.refreshLandings(id, force: true)
        let t = try #require(engine.factories.factory(id)?.run?.tasks.first)
        var l = try #require(engine.factories.landing(t))
        #expect(l.state == .local && l.branch == "feature/7-do-it" && l.unpushed == 1 && l.main == "main")

        await sh("git push -q -u origin feature/7-do-it", in: git.appendingPathComponent("repo-wt-7"))
        await engine.factories.refreshLandings(id, force: true)
        l = try #require(engine.factories.landing(t))
        #expect(l.state == .pushed && l.unpushed == 0)

        await sh("git merge -q --no-ff feature/7-do-it -m merge && git push -q origin main", in: repo)
        await engine.factories.refreshLandings(id, force: true)
        #expect(engine.factories.landing(t)?.state == .main)

        let outcome = await engine.actions.run("factory.board", ["factory": "Line"], channel: .ui)
        guard case .done(let r) = outcome else { Issue.record("\(outcome)"); return }
        let lanes: [JSONValue] = r.data["lanes"]?.array ?? []
        let ids: [String] = lanes.map { $0["id"]?.string ?? "" }
        #expect(ids == ["upNext", "working", "needsYou", "review", "done"])
        let cards: [JSONValue] = lanes.flatMap { $0["cards"]?.array ?? [] }
        let landing = cards.first { $0["workItem"]?.int == 7 }?["landing"]
        #expect(landing?["state"]?.string == "main")
        #expect(landing?["branch"]?.string == "feature/7-do-it")
        let inMain: [Int] = r.data["main"]?["inMain"]?.array?.compactMap(\.int) ?? []
        #expect(inMain == [7])
        #expect(r.speech.contains("In main: #7."))
        #expect(engine.factoryStatus().first?["mainText"]?.string == "In main: #7.")
        #expect(engine.sessionJSON(s)["factory"]?["name"]?.string == "Line")
    }

    // MARK: Finishing up, sessions about a factory, the archive

    @Test func aFactoryFinishingUpKeepsRunningOrStopsAtOnce() async throws {
        let (engine, id) = try factoryEngine(items: [TrackerBacklog.Item(id: 7, title: "Do it", scope: "alpha", assignee: "Me", mine: true)])
        tick(engine)
        let i = try #require(engine.factories.list.firstIndex { $0.id == id })
        engine.factories.list[i].run?.status = .windingDown
        let kept = await engine.actions.run("factory.start", ["factory": "Line"], channel: .ui)
        guard case .done(let r) = kept else { Issue.record("\(kept)"); return }
        #expect(r.speech == "Line keeps running.")
        #expect(engine.factories.factory(id)?.run?.status == .running)
        #expect(engine.factories.factory(id)?.run?.tasks.count == 1)

        engine.factories.list[i].run?.status = .windingDown
        let stopped = await engine.actions.run("factory.stop", ["factory": "Line"], channel: .ui)
        guard case .done = stopped else { Issue.record("\(stopped)"); return }
        #expect(engine.factories.factory(id)?.run?.status == .stopped)
        #expect(engine.factories.factory(id)?.run?.stopped != nil)
    }

    @Test func factoriesListOnlyForTheirProjectAndSessionsAboutOneSayWhichFactory() async throws {
        let (engine, id) = try factoryEngine(items: [])
        var rules = FactoryRules()
        rules.scopes = ["beta"]
        let other = engine.factories.save(id: nil, name: "Other", rules: rules)
        #expect(engine.factories.relevant(to: "alpha").map(\.id) == [id])
        #expect(Set(engine.factories.relevant(to: nil).map(\.id)) == [id, other])
        let status = await engine.actions.run("factories.status", ["scope": "beta"], channel: .ui)
        guard case .done(let r) = status else { Issue.record("\(status)"); return }
        #expect(r.data["factories"]?.array?.compactMap { $0["id"]?.string } == [other])
        #expect(r.data["factories"]?.array?.first?["scopes"]?.array?.compactMap(\.string) == ["beta"])

        let c = RemoteClient(FakeConnection())
        let made = try await engine.call("session.new", ["space": "build", "factory": .string(id), "message": "Why is it slow?"], from: c)
        let s = try #require(engine.sessions.session(made["id"]?.string))
        #expect(s.space == .build && s.project == "alpha" && s.about == "factory:\(id)")
        #expect(engine.factories.sessions(about: id).map(\.id) == [s.id])
        let list = try await engine.call("sessions.list", [:], from: c)
        let item = list["sessions"]?.array?.first { $0["id"]?.string == s.id }
        #expect(item?["aboutFactory"]?["name"]?.string == "Line")
        await #expect(throws: RemoteError.self) {
            _ = try await engine.call("session.new", ["space": "build", "factory": "nope"], from: c)
        }
    }

    @Test func anEmptyNewSessionIsNeitherListedNorKeptAndTheFirstMessageSavesIt() throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let s = hub.newSession(project: "alpha", show: true, space: .plan)
        #expect(s.keeping == .undecided && s.isEmptyDraft)
        #expect(!hub.planSessions.contains { $0.id == s.id })
        hub.setKeeping(s, .incognito)
        #expect(s.isIncognito && s.keepingNote != nil)
        hub.setKeeping(s, .saved)
        #expect(s.keeping == .undecided && s.keepingNote == nil)
        s.chat.items.append(.init(role: .user, text: "Hello"))
        #expect(!s.isEmptyDraft && hub.planSessions.contains { $0.id == s.id })
        hub.discardIfEmpty(s)
        #expect(hub.session(s.id) != nil)

        let empty = hub.newSession(project: "alpha", show: true, space: .plan)
        hub.discardIfEmpty(empty)
        #expect(hub.session(empty.id) == nil)

        let attached = hub.newSession(project: "alpha", subject: .text("A follow-up", title: "Follow-up", project: "alpha"),
                                      about: "alpha/followups/x", show: false, space: .plan, attached: true)
        attached.chat.items.append(.init(role: .user, text: "What next?"))
        #expect(attached.keeping == .undecided)
        #expect(!hub.planSessions.contains { $0.id == attached.id })
        #expect(hub.attachedSession(about: "alpha/followups/x")?.id == attached.id)
        hub.addToPlanSessions(attached)
        #expect(hub.planSessions.contains { $0.id == attached.id })
    }

    @Test func archivedSessionsComeBackWhenSomethingIsLeftAndTheArchiveIsCleanedUp() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let c = RemoteClient(FakeConnection())

        let kept = hub.newSession(title: "Kept", project: "alpha", show: false, space: .plan)
        kept.chat.items.append(.init(role: .user, text: "Plan the release"))
        kept.chat.items.append(.init(role: .assistant, text: "Here is a plan."))
        kept.claudeSessionID = "gone-\(UUID().uuidString)"
        hub.setArchived(kept, true)
        #expect(kept.archivedAt != nil)
        let back = try await engine.call("session.restore", ["id": .string(kept.id)], from: c)
        #expect(back["restored"]?.bool == true && kept.archived == false)
        #expect(kept.claudeSessionID == nil)
        #expect(kept.pendingSetup?.contains("**Me:** Plan the release") == true)

        let empty = hub.newSession(title: "Empty", project: "alpha", show: false, space: .plan)
        hub.setArchived(empty, true)
        let gone = try await engine.call("session.restore", ["id": .string(empty.id)], from: c)
        #expect(gone["gone"]?.bool == true && hub.session(empty.id) == nil)

        let old = hub.newSession(title: "Old", project: "alpha", show: false, space: .plan)
        old.chat.items.append(.init(role: .user, text: "Hi"))
        hub.setArchived(old, true)
        old.archivedAt = Date().addingTimeInterval(-40 * 86_400)
        hub.setArchived(kept, true)
        hub.cleanUpArchive()
        #expect(hub.session(old.id) == nil && hub.session(kept.id) != nil)
        defaults.set(0, forKey: ArchiveCleanup.key)
        kept.archivedAt = Date().addingTimeInterval(-400 * 86_400)
        hub.cleanUpArchive()
        #expect(hub.session(kept.id) != nil)
    }

    @Test func aQuestionSentToTheOverviewShowsInTheSessionAndIsAnsweredInEither() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let overseer = hub.ensureOverseer()
        let s = hub.newSession(title: "Spike", project: "alpha", show: false, space: .build)
        hub.execute(.send(to: overseer.id, text: "NEEDS: Which SDK? Options: (1) Mapbox (2) Google", from: s.id))
        #expect(s.overviewAsk?.options == ["Mapbox", "Google"])
        #expect(s.crewState == .waiting)
        let c = RemoteClient(FakeConnection())
        let list = try await engine.call("sessions.list", [:], from: c)
        #expect(list["sessions"]?.array?.first { $0["id"]?.string == s.id }?["asks"]?["question"]?.string == "Which SDK?")
        hub.answerOverviewAsk(s, "Mapbox")
        #expect(s.overviewAsk == nil)

        hub.execute(.send(to: overseer.id, text: "NEEDS: Go on?", from: s.id))
        hub.execute(.send(to: s.id, text: "Yes, go on.", from: overseer.id))
        #expect(s.overviewAsk == nil)
        hub.execute(.send(to: overseer.id, text: "Part 1 done.", from: s.id))
        #expect(s.overviewAsk == nil)
    }

    @Test func writingInTheSessionSettlesWhatItAskedTheOverview() throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let overseer = hub.ensureOverseer()
        let s = hub.newSession(title: "Buttons", project: "alpha", show: false, space: .build)
        hub.execute(.send(to: overseer.id, text: "NEEDS: Which style? Options: (1) A (2) B (3) C", from: s.id))
        hub.send("Neither: make them rounder", in: s, from: ChatSender.app)
        #expect(s.overviewAsk != nil)
        hub.send("Neither: make them rounder", in: s)
        #expect(s.overviewAsk == nil)
        #expect(s.crewState != .waiting)

        hub.execute(.send(to: overseer.id, text: "NEEDS: Rounder still?", from: s.id))
        hub.deliver("Carry on with the icons.", to: s, from: "the factory")
        #expect(s.overviewAsk != nil)

        hub.execute(.send(to: overseer.id, text: "NEEDS: Ship it?", from: s.id))
        hub.send("yes", in: s, from: ChatSender.voice)
        #expect(s.overviewAsk == nil)
    }

    @Test func aQuestionLeftBehindInTheLeadNoLongerWaits() throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let lead = hub.newSession(title: "Icons", project: "alpha", role: .lead, show: false, space: .build)
        let member = hub.newSession(title: "Icons: buttons", project: "alpha", role: .member, parentID: lead.id, show: false, space: .build)
        lead.chat.items.append(.init(role: .assistant, text: "Which style?\n\n```choices\nA\nB\nC\n```", at: Date().addingTimeInterval(-60)))
        #expect(lead.crewState == .waiting)
        #expect(lead.waitingChoices != nil)

        hub.send("Neither: rounder, like the sketch", in: member)
        #expect(lead.crewState != .waiting)
        #expect(lead.waitingChoices == nil)
        #expect(lead.questionLeftBehind)
        #expect(WorkSession(record: lead.record).questionSettledAt == lead.questionSettledAt)

        lead.chat.items.append(.init(role: .assistant, text: "Ship it?\n\n```choices\nYes\nNo\n```"))
        #expect(lead.crewState == .waiting)
        #expect(!lead.questionLeftBehind)
    }

    @Test func theOverviewsQuestionAboutASessionIsLeftBehindWhenTheUserWritesThere() throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let overseer = hub.ensureOverseer()
        let s = hub.newSession(title: "Icons", project: "alpha", show: false, space: .build)
        let other = hub.newSession(title: "Docs", project: "alpha", show: false, space: .build)
        let past = Date().addingTimeInterval(-60)
        overseer.chat.items.append(.init(role: .user, text: "✉ Icons\nDone the drafts.", at: past))
        overseer.chat.items.append(.init(role: .assistant, text: "Icons asks: A, B or C?\n\n```choices\nA\nB\nC\n```", at: past))
        hub.send("hello", in: other)
        #expect(overseer.crewState == .waiting)
        hub.send("B, but rounder", in: s)
        #expect(overseer.crewState != .waiting)
    }

    @Test func aStuckQuestionCanBeDismissed() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let s = hub.newSession(title: "Icons", project: "alpha", show: false, space: .build)
        s.chat.items.append(.init(role: .assistant, text: "Which?\n\n```choices\nA\nB\n```", at: Date().addingTimeInterval(-60)))
        #expect(s.crewState == .waiting)
        let c = RemoteClient(FakeConnection())
        let r = try await engine.call("session.dismissQuestion", ["id": .string(s.id)], from: c)
        #expect(r["dismissed"]?.bool == true)
        #expect(s.crewState != .waiting && s.waitingChoices == nil && s.questionLeftBehind)
        #expect(try await engine.call("session.dismissQuestion", ["id": .string(s.id)], from: c)["dismissed"]?.bool == false)

        let overseer = hub.ensureOverseer()
        hub.execute(.send(to: overseer.id, text: "NEEDS: Go on?", from: s.id))
        #expect(s.crewState == .waiting)
        #expect(hub.dismissQuestion(s))
        #expect(s.overviewAsk == nil && s.crewState != .waiting)
    }

    @Test func aSessionArchivesOnlyOnTheUsersWord() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let s = hub.newSession(title: "Done work", project: "alpha", show: false, space: .build)
        s.chat.items.append(.init(role: .user, text: "great then we are done"))
        hub.execute(.archive(to: s.id, from: s.id))
        #expect(!hub.isArchived(s))
        #expect(s.archiveAsk && s.crewState == .waiting)
        let c = RemoteClient(FakeConnection())
        let list = try await engine.call("sessions.list", [:], from: c)
        #expect(list["sessions"]?.array?.first { $0["id"]?.string == s.id }?["asksArchive"]?.bool == true)

        _ = try await engine.call("session.archiveAnswer", ["id": .string(s.id), "archive": false], from: c)
        #expect(!s.archiveAsk && !hub.isArchived(s))

        hub.execute(.archive(to: s.id, from: s.id))
        #expect(s.archiveAsk)
        let r = try await engine.call("session.archiveAnswer", ["id": .string(s.id), "archive": true], from: c)
        #expect(r["archived"]?.bool == true && hub.isArchived(s))

        let t = hub.newSession(title: "Picked", project: "alpha", show: false, space: .build)
        t.chat.items.append(.init(role: .user, text: "Archive this session"))
        hub.execute(.archive(to: t.id, from: t.id))
        #expect(hub.isArchived(t) && !t.archiveAsk)
    }

    @Test func aDismissedQuestionIsMarkedInTheConversation() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let s = hub.newSession(title: "Icons", project: "alpha", show: false, space: .build)
        let asked = Date().addingTimeInterval(-30)
        s.chat.items.append(.init(role: .assistant, text: "Which?\n\n```choices\nA\nB\n```", at: asked))
        #expect(hub.dismissQuestion(s))
        #expect(s.isDismissed(s.chat.items[s.chat.items.count - 1]))
        #expect(WorkSession(record: s.record).dismissedQuestions.count == 1)
        let c = RemoteClient(FakeConnection())
        let got = try await engine.call("session.get", ["id": .string(s.id)], from: c)
        #expect(got["items"]?.array?.last { $0["role"]?.string == "assistant" }?["dismissed"]?.bool == true)

        s.archiveAsk = true
        #expect(hub.dismissQuestion(s))
        #expect(!s.archiveAsk && !hub.isArchived(s))
    }

    @Test func theLastQueuedMessageCanBeTakenBackRemotely() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let s = hub.newSession(title: "Busy", project: "alpha", show: false, space: .build)
        let item = ClaudeChat.Item(role: .user, text: "Also do the icons")
        s.chat.items.append(item)
        s.queued.append(.init(itemID: item.id, message: .init(text: "Also do the icons", spoken: false), display: "Also do the icons", attachments: [], from: nil))
        let c = RemoteClient(FakeConnection())
        let list = try await engine.call("sessions.list", [:], from: c)
        #expect(list["sessions"]?.array?.first { $0["id"]?.string == s.id }?["canTakeBack"]?.bool == true)
        let r = try await engine.call("session.cancelMessage", ["id": .string(s.id)], from: c)
        #expect(r["taken"]?.bool == true && r["text"]?.string == "Also do the icons")
        #expect(s.queued.isEmpty && !s.chat.items.contains { $0.id == item.id })
        #expect(try await engine.call("session.cancelMessage", ["id": .string(s.id)], from: c)["taken"]?.bool == false)
    }

    @Test func questionsOnFinishedWorkStopWaitingOnTheirOwn() throws {
        let (engine, id) = try factoryEngine(items: [TrackerBacklog.Item(id: 7, title: "Do it", scope: "alpha", assignee: "Me", mine: true)])
        tick(engine)
        let task = try #require(engine.factories.factory(id)?.run?.tasks.first)
        let s = try #require(engine.sessions.session(task.sessionID))
        engine.factories.asked(from: s.id, text: "A or B?", options: ["A", "B"], checkpoint: nil)
        s.chat.items.append(.init(role: .assistant, text: "Which?\n\n```choices\nA\nB\n```", at: Date().addingTimeInterval(-30)))
        #expect(s.crewState == .waiting)
        tick(engine)
        #expect(engine.factories.factory(id)?.run?.openQuestions.count == 1)

        let i = try #require(engine.factories.list.firstIndex { $0.id == id })
        engine.factories.list[i].run?.tasks[0].finished = Date()
        tick(engine)
        let f = try #require(engine.factories.factory(id))
        #expect(f.run?.openQuestions.isEmpty == true)
        #expect(f.run?.questions.first?.coveredBy == "the work finished")
        #expect(f.run?.answeredForYou.isEmpty == true)
        let card = engine.factories.boardJSON(f)["lanes"]?.array?.flatMap { $0["cards"]?.array ?? [] }.first { $0["workItem"]?.int == 7 }
        #expect(card != nil && card?["waits"] == nil)

        engine.sessions.staleTicked = .distantPast
        engine.sessions.settleStaleQuestions()
        #expect(s.crewState != .waiting)
        #expect(s.chat.items.last?.text == "This question no longer needs you: #7 is done.")
    }

    @Test func aFactoryQuestionTheSessionWentOnFromCloses() throws {
        let (engine, id) = try factoryEngine(items: [TrackerBacklog.Item(id: 7, title: "Do it", scope: "alpha", assignee: "Me", mine: true)])
        tick(engine)
        let task = try #require(engine.factories.factory(id)?.run?.tasks.first)
        let lead = try #require(engine.sessions.session(task.sessionID))
        let member = engine.sessions.newSession(title: "Part", project: "alpha", role: .member, parentID: lead.id, show: false, space: .build)
        engine.factories.asked(from: lead.id, text: "Lead asks?", options: [], checkpoint: nil)
        engine.factories.asked(from: member.id, text: "Member asks?", options: [], checkpoint: nil)
        let later = Date().addingTimeInterval(5)
        lead.chat.items.append(.init(role: .user, text: "[From Part]\nHalfway.", at: later))
        lead.chat.items.append(.init(role: .assistant, text: "Noted.", at: later.addingTimeInterval(1)))
        member.chat.items.append(.init(role: .user, text: "[From Do it (lead)]\nUse B.", at: later))
        member.chat.items.append(.init(role: .assistant, text: "Going with B.", at: later.addingTimeInterval(1)))
        tick(engine)
        let open = engine.factories.factory(id)?.run?.openQuestions.map(\.text)
        #expect(open == ["Lead asks?"])
    }


    @Test func quickTasksSplitIntoTitlesAndQueueFirstInAFactory() async throws {
        #expect(MindWheelEngine.quickTitles("- Fix login\n\n2. Add logout\n* [ ] x\n• Dark mode  ") == ["Fix login", "Add logout", "[ ] x", "Dark mode"])
        #expect(MindWheelEngine.createdNumber("created 1234 https://dev.azure.com/x/1234") == 1234)
        #expect(MindWheelEngine.createdNumber("Created work item #77.") == 77)
        #expect(MindWheelEngine.createdNumber("nothing") == nil)

        let (engine, id) = try factoryEngine(items: [
            TrackerBacklog.Item(id: 7, title: "By the rules", scope: "alpha", assignee: "Me", mine: true),
            TrackerBacklog.Item(id: 9, title: "Someone else's", scope: "alpha", assignee: "Ann"),
        ])
        let i = try #require(engine.factories.list.firstIndex { $0.id == id })
        engine.factories.list[i].run = nil
        let c = RemoteClient(FakeConnection())
        let r = try await engine.call("action.run", ["name": "factory.queue", "params": ["factory": .string(id), "work_items": ["9"]]], from: c)
        #expect(r["status"]?.string == "done", "\(r)")
        #expect(engine.factories.factory(id)?.queued == [9])
        let f = try #require(engine.factories.factory(id))
        let next = engine.factories.boardJSON(f)["lanes"]?.array?.first { $0["id"]?.string == "upNext" }?["cards"]?.array ?? []
        #expect(next.map { $0["workItem"]?.int } == [9, 7])
        #expect(next.first?["queued"]?.bool == true)

        engine.factories.list[i].run = FactoryRun(endsAt: nil)
        tick(engine)
        #expect(engine.factories.factory(id)?.run?.tasks.map(\.workItem) == [9])
        #expect(engine.factories.factory(id)?.queued.isEmpty == true)
        await #expect(throws: RemoteError.self) { _ = try await engine.call("work.create", ["scope": "alpha"], from: c) }
    }


    @Test func testingFindsTheAppsAProjectWorksOnInOtherRepositories() throws {
        let engine = try makeEngine()
        let repos = FileManager.default.temporaryDirectory.appendingPathComponent("kb-repos-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: repos) }
        func file(_ path: String, _ text: String) throws {
            let url = repos.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        try file("app-ios/.git/HEAD", "ref")
        try file("app-ios/Shop.xcodeproj/project.pbxproj", "SDKROOT = iphoneos;")
        try file("app-ios/Shop/App.swift", "")
        try file("app-android/.git/HEAD", "ref")
        try file("app-android/settings.gradle.kts", "")
        try file("app-android/gradlew", "")
        try file("app-android/app/build.gradle.kts", "plugins { id(\"com.android.application\") }")
        let ios = repos.appendingPathComponent("app-ios").standardizedFileURL.path
        try file("twin-ios/.git", "gitdir: \(ios)/.git/worktrees/twin\n")
        try file("twin-ios/Shop/App.swift", "")

        let hub = engine.sessions
        let lead = hub.newSession(title: "Overwatch", project: "alpha", role: .lead, show: false, space: .build)
        let twin = hub.newSession(title: "Twin iOS", project: "alpha", role: .member, parentID: lead.id, show: false, space: .build,
                                  workingDirectory: repos.appendingPathComponent("twin-ios"))
        _ = hub.newSession(title: "Twin Android", project: "alpha", role: .member, parentID: lead.id, show: false, space: .build,
                           workingDirectory: repos.appendingPathComponent("app-android/app"))
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let found = engine.tests.candidates("alpha", repos: [], instructions: "", home: home)
        #expect(Set(found.map(\.path)) == [ios, repos.appendingPathComponent("app-android").standardizedFileURL.path])
        #expect(Set(found.flatMap(\.found)) == [.ios, .android])

        var asked: [String] = []
        engine.tests.onAskToSetUp = { asked.append($0.id) }
        engine.tests.askToSetUp(twin)
        #expect(asked == [lead.id])
        let plan = engine.tests.center.store["alpha"]
        #expect(Set(plan.targets.map(\.type)) == [.ios, .android])
        #expect(plan.targets.allSatisfy { $0.repo.hasPrefix(repos.standardizedFileURL.path) })

        engine.tests.notNow("alpha")
        engine.tests.askToSetUp(lead)
        #expect(asked == [lead.id])
    }


    @Test func mergedWorkFinishesItselfAndOpenPullRequestsAskForReview() async throws {
        let (engine, id) = try factoryEngine(items: [
            TrackerBacklog.Item(id: 7, title: "Merged", scope: "alpha", assignee: "Me", mine: true),
            TrackerBacklog.Item(id: 8, title: "In a PR", scope: "alpha", assignee: "Me", mine: true),
        ], parallel: 2)
        let i = try #require(engine.factories.list.firstIndex { $0.id == id })
        engine.factories.list[i].rules.openPRs = true
        engine.factories.list[i].rules.completePRs = false
        tick(engine)
        tick(engine)
        let tasks = try #require(engine.factories.factory(id)?.run?.tasks)
        #expect(tasks.map(\.workItem) == [7, 8])
        engine.factories.landingsChecked[id] = Date()
        engine.factories.landings[tasks[0].sessionID] = WorkLanding(state: .main, branch: "wi/7")
        let pr = WorkPR(number: 41, url: "https://dev.azure.com/x/_git/r/pullrequest/41", state: .open, head: "wi/8", base: "main")
        engine.factories.landings[tasks[1].sessionID] = WorkLanding(state: .pullRequest, branch: "wi/8", pr: pr)
        engine.factories.list[i].run?.tasks[1].outcome = "PR opened"
        tick(engine)

        var f = try #require(engine.factories.factory(id))
        #expect(f.run?.tasks[0].isActive == false)
        #expect(f.run?.tasks[0].outcome == "Merged into main")
        let lanes = Dictionary(uniqueKeysWithValues: engine.factories.lanes(f).map { ($0.task.workItem, $0.lane) })
        #expect(lanes[7] == .done)
        #expect(lanes[8] == .needsYou)
        let waits = engine.factories.waits(f.run!.tasks[1], in: f)
        #expect(waits?["kind"]?.string == "review")
        #expect(waits?["pr"]?["number"]?.int == 41)

        let c = RemoteClient(FakeConnection())
        let r = try await engine.call("action.run", ["name": "factory.review", "params": ["factory": .string(id), "work_item": 8, "decision": "others"]], from: c)
        #expect(r["status"]?.string == "done", "\(r)")
        f = try #require(engine.factories.factory(id))
        #expect(engine.factories.waits(f.run!.tasks[1], in: f) == nil)
        #expect(Dictionary(uniqueKeysWithValues: engine.factories.lanes(f).map { ($0.task.workItem, $0.lane) })[8] == .review)

        engine.factories.list[i].rules.completePRs = true
        engine.factories.list[i].run?.tasks[1].reviewLeft = nil
        f = try #require(engine.factories.factory(id))
        #expect(engine.factories.waits(f.run!.tasks[1], in: f) == nil)
    }

    @Test func aSessionsAskAboutTheBoardWaitsOnItsCardWithButtonsAndFactoryAnswerAnswersIt() async throws {
        let (engine, id) = try factoryEngine(items: [
            TrackerBacklog.Item(id: 7, title: "Board", scope: "alpha", assignee: "Me", mine: true),
            TrackerBacklog.Item(id: 8, title: "Words", scope: "alpha", assignee: "Me", mine: true),
        ], parallel: 2)
        tick(engine)
        tick(engine)
        let tasks = try #require(engine.factories.factory(id)?.run?.tasks)
        #expect(tasks.map(\.workItem) == [7, 8])
        engine.tracker.kindCache["alpha"] = "azure-devops"
        var moved: [[String]] = []
        engine.trackerFlow.run = { args in
            if args.starts(with: ["tracker", "column"]) || args.starts(with: ["tracker", "state"]) && args.count > 2 && args[1] == "state" { moved.append(args) }
            return ""
        }
        let states = [TrackerState(name: "New", category: "Proposed"), TrackerState(name: "In Progress", category: "InProgress"),
                      TrackerState(name: "Resolved", category: "Resolved"), TrackerState(name: "Done", category: "Completed")]
        let board = [TrackerColumn(name: "Active", state: "In Progress"), TrackerColumn(name: "In PR", state: "In Progress"),
                     TrackerColumn(name: "Resolved", state: "Resolved")]
        let sessions = try tasks.map { try #require(engine.sessions.session($0.sessionID)) }
        sessions[0].trackerAsk = TrackerAsk(workItem: 7, title: "Board", type: "Bug", event: .pr, current: "In Progress", suggested: nil,
                                            states: states, tags: [], scope: "alpha", scopeTitle: "Alpha", tracker: "Azure DevOps",
                                            column: "Active", columns: board, suggestedColumn: "In PR")
        sessions[1].trackerAsk = TrackerAsk(workItem: 8, title: "Words", type: "Bug", event: .pr, current: "In Progress", suggested: nil,
                                            states: states, tags: [], scope: "alpha", scopeTitle: "Alpha", tracker: "Azure DevOps")

        let f = try #require(engine.factories.factory(id))
        let waits = try #require(engine.factories.waits(tasks[0], in: f))
        #expect(waits["kind"] == "session" && waits["trackerAsk"]?["workItem"]?.int == 7)
        let options = waits["options"]?.array?.compactMap { $0.string }
        #expect(options == ["Move to In PR (stays In Progress)", "Leave it"], "buttons, never only a field")
        let none = engine.factories.waits(tasks[1], in: f)?["options"]?.array?.compactMap { $0.string }
        #expect(none == ["Set to Resolved", "Set to Done", "Leave it"], "no suggestion: its next states")

        let c = RemoteClient(FakeConnection())
        let r = try await engine.call("action.run", ["name": "factory.answer", "params": ["factory": .string(id), "work_item": 7,
                                                                                          "answer": "Move to In PR (stays In Progress)"]], from: c)
        #expect(r["status"]?.string == "done", "\(r)")
        #expect(sessions[0].trackerAsk == nil && moved.first?.starts(with: ["tracker", "column", "--column", "In PR", "7"]) == true)
        #expect(engine.factories.waits(tasks[0], in: try #require(engine.factories.factory(id))) == nil)

        let unclear = try await engine.call("action.run", ["name": "factory.answer", "params": ["factory": .string(id), "work_item": 8,
                                                                                                "answer": "hmm, not sure"]], from: c)
        #expect(unclear["status"]?.string == "failed", "\(unclear)")
        #expect(sessions[1].trackerAsk != nil)
        let no = try await engine.call("action.run", ["name": "factory.answer", "params": ["factory": .string(id), "work_item": 8, "answer": "no"]], from: c)
        #expect(no["status"]?.string == "done", "\(no)")
        #expect(sessions[1].trackerAsk == nil && moved.count == 1)
        #expect(sessions[1].chat.items.last?.text == "Left #8 as it is.")
    }

    @Test func askBeforeDoneAsksWithButtonsAndMovesOrKeepsMergedWork() throws {
        let (engine, id) = try factoryEngine(items: [
            TrackerBacklog.Item(id: 7, title: "Moves", scope: "alpha", assignee: "Me", mine: true),
            TrackerBacklog.Item(id: 8, title: "Stays", scope: "alpha", assignee: "Me", mine: true),
            TrackerBacklog.Item(id: 9, title: "Own words", scope: "alpha", assignee: "Me", mine: true),
        ], parallel: 3)
        let i = try #require(engine.factories.list.firstIndex { $0.id == id })
        engine.factories.list[i].rules.askBeforeDone = true
        tick(engine)
        tick(engine)
        tick(engine)
        let tasks = try #require(engine.factories.factory(id)?.run?.tasks)
        #expect(tasks.map(\.workItem) == [7, 8, 9])
        engine.factories.landingsChecked[id] = Date()
        for t in tasks {
            let pr = WorkPR(number: 40 + t.workItem, state: .merged, head: "wi/\(t.workItem)", base: "main")
            engine.factories.landings[t.sessionID] = WorkLanding(state: .main, branch: "wi/\(t.workItem)", pr: pr)
        }
        tick(engine)
        tick(engine)

        var f = try #require(engine.factories.factory(id))
        #expect(f.run?.tasks.allSatisfy(\.isActive) == true)
        let asked = f.run?.openQuestions ?? []
        #expect(asked.count == 3, "it asks once per task, not every tick")
        #expect(asked.allSatisfy { $0.options == [FactoryQuestion.moveToDone, FactoryQuestion.keepInReview] && $0.asksAboutMerged })
        let lanes = Dictionary(uniqueKeysWithValues: engine.factories.lanes(f).map { ($0.task.workItem, $0.lane) })
        #expect(lanes.values.allSatisfy { $0 == .needsYou })
        #expect(engine.factories.waits(f.run!.tasks[0], in: f)?["options"]?.array?.count == 2)
        #expect(asked.allSatisfy { !FactoryDecisions.holdsTask($0) })

        func question(_ item: Int) throws -> UUID { try #require(asked.first { $0.workItem == item }?.id) }
        engine.factories.answer(id, try question(7), answer: FactoryQuestion.moveToDone)
        engine.factories.answer(id, try question(8), answer: FactoryQuestion.keepInReview)
        engine.factories.answer(id, try question(9), answer: "Wait until the release notes are in")
        tick(engine)

        f = try #require(engine.factories.factory(id))
        let run = try #require(f.run)
        #expect(run.tasks[0].isActive == false && run.tasks[0].outcome == "Merged into main")
        #expect(run.tasks[1].isActive && run.tasks[1].keptInReview == true)
        #expect(run.tasks[2].isActive && run.tasks[2].keptInReview == true)
        #expect(run.openQuestions.isEmpty, "kept items aren't asked again")
        let after = Dictionary(uniqueKeysWithValues: engine.factories.lanes(f).map { ($0.task.workItem, $0.lane) })
        #expect(after[7] == .done && after[8] == .review && after[9] == .review)
        #expect(!engine.factories.occupiesSlot(run.tasks[1], in: f))
        #expect(FactoryLane.canFinish(run.tasks[1], lane: .review, busy: false))
    }

    @Test func mergedWorkMovesToDoneByItselfByDefault() throws {
        let (engine, id) = try factoryEngine(items: [TrackerBacklog.Item(id: 7, title: "Merged", scope: "alpha", assignee: "Me", mine: true)])
        tick(engine)
        let t = try #require(engine.factories.factory(id)?.run?.tasks.first)
        #expect(engine.factories.factory(id)?.rules.askBeforeDone == false)
        engine.factories.landingsChecked[id] = Date()
        let pr = WorkPR(number: 3, state: .merged, head: "wi/7", base: "develop")
        engine.factories.landings[t.sessionID] = WorkLanding(state: .mergedElsewhere, branch: "wi/7", main: "main", pr: pr)
        tick(engine)
        let f = try #require(engine.factories.factory(id))
        #expect(f.run?.tasks.first?.outcome == "Merged into develop")
        #expect(f.run?.openQuestions.isEmpty == true)
        #expect(engine.factories.lanes(f).first?.lane == .done)
    }

    @Test func aYesNoFactoryQuestionWithoutOptionsGetsYesAndNo() throws {
        let (engine, id) = try factoryEngine(items: [TrackerBacklog.Item(id: 7, title: "Do it", scope: "alpha", assignee: "Me", mine: true)])
        tick(engine)
        let s = try #require(engine.factories.factory(id)?.run?.tasks.first?.sessionID)
        engine.sessions.execute(.factoryAsk(from: s, text: "Should I also update the Android strings?", options: [], checkpoint: nil))
        engine.sessions.execute(.factoryAsk(from: s, text: "What should the button say?", options: [], checkpoint: nil))
        let qs = engine.factories.allOpenQuestions()
        #expect(qs.first { $0.text.hasPrefix("Should") }?.options == ["Yes", "No"])
        #expect(qs.first { $0.text.hasPrefix("What") }?.options == [])
    }

}

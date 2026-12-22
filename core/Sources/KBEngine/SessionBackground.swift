import Foundation
import KBCore

/// Claude Code background sessions a MindWheel session started itself (a project's skill running `claude --bg`): they
/// show under it as its crew, with their transcripts and state, while Claude Code runs them. Their lead talks to them
/// its own way; the user can write to one from MindWheel too, or open it in a terminal.
extension SessionHub {
    /// A session's command started background sessions: look for them for a few minutes.
    func expectBackground(from lead: String, names: [String], resumes: [String] = []) {
        guard let s = session(lead) else { return }
        backgroundSpawns.append(BackgroundSpawn(lead: s.id, names: names, at: Date(), resumes: resumes))
        backgroundChecked = .distantPast
    }

    var backgroundMembers: [WorkSession] { list.filter { $0.background != nil } }

    /// On the crew tick: every few seconds while one is expected or one is still alive, read `claude agents` and the
    /// transcripts.
    func followBackground(now: Date = Date()) {
        guard engine.claudeExecutable != nil else { return }
        loadIfNeeded()
        backgroundSpawns.removeAll { !$0.anyTime && now.timeIntervalSince($0.at) > BackgroundSpawn.window }
        noteBackgroundCommands(now: now)
        let alive = backgroundMembers.contains { $0.backgroundState != .stopped }
        let unread = backgroundChecked == .distantPast && !backgroundMembers.isEmpty
        let expected = backgroundSpawns.contains { !$0.anyTime }
        guard expected || alive || unread || backgroundSpawns.contains(where: \.anyTime), !backgroundChecking,
              now.timeIntervalSince(backgroundChecked) > (expected ? 4 : 20) * engine.calmFactor else { return }
        backgroundChecking = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            let r = await engine.runClaudeCLI(["agents", "--json", "--all"])
            backgroundChecking = false
            guard let r, r.status == 0 else { return }
            backgroundChecked = Date()
            update(with: BackgroundSession.parse(Data(r.stdout.utf8)))
        }
    }

    /// The `claude --bg` commands sessions ran (whether or not the hook saw them, and before MindWheel last
    /// started): the sessions they started or woke are theirs whenever they show up. Sessions quiet for a day are let go.
    func noteBackgroundCommands(now: Date) {
        backgroundSpawns.removeAll { sp in sp.anyTime && (session(sp.lead).map { now.timeIntervalSince($0.updated) > 86_400 } ?? true) }
        for s in list where s.background == nil && s.role != .overseer && now.timeIntervalSince(s.updated) < 86_400 {
            let seen = backgroundScanned[s.id] ?? 0
            guard s.chat.items.count != seen else { continue }
            backgroundScanned[s.id] = s.chat.items.count
            let fresh = s.chat.items.count > seen ? Array(s.chat.items[seen...]) : s.chat.items
            let commands = fresh.filter { $0.role == .tool && $0.text.hasPrefix("Bash\t") }.map(\.text)
            guard var sp = BackgroundSpawn.fromCommands(commands, lead: s.id) else { continue }
            if let i = backgroundSpawns.firstIndex(where: { $0.anyTime && $0.lead == s.id }) {
                sp.names = Array(Set(sp.names + backgroundSpawns[i].names)).sorted()
                sp.resumes = Array(Set(sp.resumes + backgroundSpawns[i].resumes)).sorted()
                backgroundSpawns[i] = sp
            } else {
                backgroundSpawns.append(sp)
            }
        }
    }

    func update(with running: [BackgroundSession]) {
        var changed = false
        let known = Set(list.compactMap { $0.background == nil ? nil : $0.claudeSessionID })
        for (leadID, b) in BackgroundSpawn.adopt(backgroundSpawns, sessions: running, known: known) {
            guard let lead = session(leadID) else { continue }
            adoptBackground(b, under: lead)
            changed = true
        }
        for s in backgroundMembers {
            let b = running.first { $0.sessionID == s.claudeSessionID }
            var state = b.map { BackgroundSession.crewState($0.state) } ?? .stopped
            let raw = b?.state.lowercased() ?? "stopped"
            var now: (working: Bool, line: String?) = (false, nil)
            if raw != "stopped" {
                now = BackgroundActivity.now(main: Self.tailLines(transcriptFile(s), bytes: 200_000), helpers: helpers(of: s))
                // Its own turn ended but a helper it started still works: Claude Code says idle, it isn't.
                if now.working, state == .idle || state == .stopped { state = .working }
                let line = state != .idle ? now.line : nil
                if line != s.backgroundActivity {
                    s.backgroundActivity = line
                    changed = true
                }
            } else if s.backgroundActivity != nil {
                s.backgroundActivity = nil
                changed = true
            }
            // Claude Code says blocked both when a prompt waits in it and when its turn has simply ended (often with
            // a report or a question for its lead). Only a prompt needs the user: a tool call waiting in a
            // transcript, or one the terminal shows (read from `claude logs`, which may add it a moment later).
            s.backgroundBlocked = state == .blocked
            if state == .blocked {
                let pending = BackgroundPending.prompt(transcripts: pendingTranscripts(s))
                if pending != nil, pending != s.backgroundPrompt {
                    s.backgroundPrompt = pending
                    changed = true
                }
                if pending == nil { readPrompt(s) }
                // Nothing asks: its turn has ended, or it waits on a helper that still works.
                if s.backgroundPrompt == nil { state = now.working ? .working : .idle }
            } else if s.backgroundPrompt != nil {
                s.backgroundPrompt = nil
                changed = true
            }
            if state != s.backgroundState {
                s.backgroundState = state
                s.stateSince = Date()
                changed = true
            }
            if readTranscript(s) { changed = true }
        }
        keepLeadsReachable()
        bringUndelivered()
        if changed {
            save()
            crewChanged()
            for s in backgroundMembers { remoteChanged(s) }
        }
    }

    private func adoptBackground(_ b: BackgroundSession, under lead: WorkSession) {
        if lead.role == .solo {
            lead.role = .lead
            lead.space = .build
        }
        let title = b.name.isEmpty ? "Background session \(b.id)" : b.name
        let record = SessionRecord(title: title, project: lead.project, claudeSessionID: b.sessionID,
                                   workingDirectory: b.cwd.isEmpty ? lead.workingDirectory.path : b.cwd,
                                   created: b.startedAt, role: .member, parentID: lead.id, about: lead.about, space: .build,
                                   background: BackgroundRun(id: b.id, name: b.name))
        let s = WorkSession(record: record)
        s.backgroundState = BackgroundSession.crewState(b.state)
        list.insert(s, at: 0)
        _ = readTranscript(s)
        engine.report("“\(lead.title)” started “\(title)” in Claude Code; it shows under it.")
    }

    /// Reads what was added to its transcript since the last read; true when there was something. `skipping`: lines
    /// that app wrote (MindWheel's own in a shared session); `from`: who the user lines came from.
    @discardableResult
    func readTranscript(_ s: WorkSession, skipping: String? = nil, from: String? = nil) -> Bool {
        guard let file = transcriptFile(s), let h = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        if size < s.transcriptRead { s.transcriptRead = 0 }
        guard size > s.transcriptRead else { return false }
        try? h.seek(toOffset: s.transcriptRead)
        guard let data = try? h.readToEnd(), let lastNewline = data.lastIndex(of: UInt8(ascii: "\n")) else { return false }
        let whole = data[data.startIndex...lastNewline]
        s.transcriptRead += UInt64(whole.count)
        let lines = String(decoding: whole, as: UTF8.self).split(separator: "\n").map(String.init)
        let entries = ClaudeTranscript.entries(lines, skipping: skipping)
        guard !entries.isEmpty else { return false }
        for e in entries {
            if e.role == .user, let i = s.backgroundEcho.firstIndex(where: { Self.sameMessage($0, e.text) }) {
                s.backgroundEcho.remove(at: i)
                continue
            }
            let role: ClaudeChat.Role = e.role == .user ? .user : e.role == .assistant ? .assistant : .tool
            s.chat.items.append(.init(role: role, text: e.text, at: e.at, from: role == .user ? from : nil))
        }
        s.updated = entries.last?.at ?? Date()
        return true
    }

    /// What a blocked background session asks: the prompt at the end of `claude logs` when it can be read there,
    /// otherwise the call its transcripts show waiting (a permission or a question). Nil: it waits for a reply.
    func readPrompt(_ s: WorkSession) {
        guard let b = s.background, !s.promptReading else { return }
        s.promptReading = true
        Task { @MainActor [weak self] in
            let r = await self?.engine.runClaudeCLI(["logs", b.id])
            s.promptReading = false
            guard let self else { return }
            let prompt = (r?.status == 0 ? BackgroundPrompt.parse(logs: r?.stdout ?? "") : nil)
                ?? BackgroundPending.prompt(transcripts: pendingTranscripts(s))
            guard prompt != s.backgroundPrompt, s.backgroundBlocked else { return }
            s.backgroundPrompt = prompt
            let state: CrewSessionState = prompt != nil ? .blocked : s.backgroundState == .working ? .working : .idle
            if state != s.backgroundState {
                s.backgroundState = state
                s.stateSince = Date()
                save()
            }
            crewChanged()
            remoteChanged(s)
        }
    }

    /// Answers what a background session waits for with one of its choices: MindWheel presses the keys in it.
    public func answerBackground(_ s: WorkSession, option: Int) async throws {
        guard let b = s.background, let p = s.backgroundPrompt, p.options.indices.contains(option) else { return }
        var args = ["crew", "press", b.id] + p.keys(for: option)
        if let exe = engine.claudeExecutable { args += ["--claude", exe.path] }
        s.backgroundPrompt = nil
        remoteChanged(s)
        s.chat.items.append(.init(role: .status, text: "Answered in Claude Code: \(p.options[option])"))
        _ = try await engine.cli.run(args)
        backgroundChecked = .distantPast
    }

    /// The tail of its transcript and its subagents', where a waiting call shows.
    func pendingTranscripts(_ s: WorkSession) -> [[String]] {
        guard let file = transcriptFile(s) else { return [] }
        // Only its own calls: a helper's call without a result is usually still running (a build, tests), not
        // waiting for an answer. A helper that does ask shows its prompt in the session's terminal (`claude logs`).
        return [Self.tailLines(file, bytes: 400_000)]
    }

    /// A lead whose background sessions still run must be running too: they send it their reports by name, and a
    /// lead that isn't running gets none of them (Claude Code says nobody by that name is reachable). After MindWheel
    /// was quit, or the lead's process ended, it starts the lead again without a message.
    func keepLeadsReachable(now: Date = Date()) {
        let leads = Set(backgroundMembers.filter { $0.backgroundState != .stopped }.compactMap(\.parentID))
        for id in leads {
            guard let lead = session(id), lead.background == nil, !lead.chat.isRunning, !lead.held, !lead.limitStopped,
                  !isArchived(lead), now.timeIntervalSince(leadWoken[id] ?? .distantPast) > 120 else { continue }
            leadWoken[id] = now
            startProcess(for: lead)
        }
    }

    /// A report a background session couldn't deliver because its lead wasn't running: MindWheel gives it to the
    /// lead itself (which starts it), once, and only the session's latest message, from the last day.
    func bringUndelivered(now: Date = Date()) {
        var done = defaults.stringArray(forKey: Self.deliveredKey) ?? []
        var added = false
        for s in backgroundMembers {
            guard let lead = session(s.parentID), lead.background == nil, !isArchived(lead),
                  let m = UndeliveredMessage.last(in: Self.tailLines(transcriptFile(s), bytes: 400_000)),
                  !done.contains(m.toolUseID), now.timeIntervalSince(m.at ?? now) < 86_400,
                  !backgroundMembers.contains(where: { $0.background?.name == m.to }) else { continue }
            done.append(m.toolUseID)
            added = true
            let name = s.background?.name ?? s.title
            send("\(name) couldn't reach you (you weren't running), so MindWheel brings you its message. You are now reachable as \(Self.agentName(lead)).\n\n\(m.message)",
                 in: lead, display: "Message from \(name) that couldn't reach it: \(m.summary.isEmpty ? "report" : m.summary)")
        }
        if added { defaults.set(Array(done.suffix(200)), forKey: Self.deliveredKey) }
    }

    static let deliveredKey = "backgroundMessagesBrought"

    /// Its helpers (subagents) that wrote in the last half hour, with what they were started as.
    func helpers(of s: WorkSession, now: Date = Date()) -> [BackgroundActivity.Helper] {
        guard let file = transcriptFile(s) else { return [] }
        let dir = file.deletingPathExtension().appendingPathComponent("subagents")
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { $0.pathExtension == "jsonl" }.compactMap { f in
            guard let modified = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                  now.timeIntervalSince(modified) < BackgroundActivity.longCall else { return nil }
            let meta = (try? Data(contentsOf: f.deletingPathExtension().appendingPathExtension("meta.json")))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            return BackgroundActivity.Helper(description: meta["description"] as? String ?? meta["agentType"] as? String ?? "helper",
                                             toolUseID: meta["toolUseId"] as? String ?? "",
                                             lines: Self.tailLines(f, bytes: 200_000), modified: modified)
        }
    }

    static func tailLines(_ file: URL?, bytes: UInt64) -> [String] {
        guard let file, let h = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > bytes ? size - bytes : 0)
        var lines = String(decoding: (try? h.readToEnd()) ?? Data(), as: UTF8.self).split(separator: "\n").map(String.init)
        if size > bytes, !lines.isEmpty { lines.removeFirst() }
        return lines
    }

    static func sameMessage(_ a: String, _ b: String) -> Bool {
        let norm = { (s: String) in s.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        return norm(a) == norm(b)
    }

    /// The user's message to a background session. While it runs, MindWheel writes it in as if typed there (`kb crew
    /// type`, through `claude attach`); once stopped, it wakes it with `claude --bg --resume <id> -- <message>` and no
    /// other flags, which keeps its id and options. It shows at once; its transcript doesn't add it a second time.
    func sendToBackground(_ text: String, in s: WorkSession, display: String? = nil) {
        guard let b = s.background, !text.isEmpty else { return }
        if s.backgroundState == .blocked, let p = s.backgroundPrompt, !p.options.isEmpty {
            s.chat.items.append(.init(role: .status, text: p.isPermission
                ? "It waits for a permission first. Allow it or not above, then write."
                : "It waits for an answer to its question first. Pick one above, then write."))
            remoteChanged(s)
            return
        }
        s.chat.items.append(.init(role: .user, text: display ?? text, at: Date()))
        s.backgroundEcho.append(text)
        s.updated = Date()
        save()
        crewChanged()
        remoteChanged(s)
        let running = s.backgroundState != .stopped
        Task { @MainActor [weak self] in
            guard let self else { return }
            var failure: String?
            if running {
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("mindwheel-bg-\(UUID().uuidString).txt")
                do {
                    try text.write(to: file, atomically: true, encoding: .utf8)
                    var args = ["crew", "type", b.id, "--text-file", file.path]
                    if let exe = engine.claudeExecutable { args += ["--claude", exe.path] }
                    _ = try await engine.cli.run(args)
                } catch {
                    failure = error.localizedDescription
                }
                try? FileManager.default.removeItem(at: file)
            } else if let sid = s.claudeSessionID {
                let r = await engine.runClaudeCLI(["--bg", "--resume", sid, "--", text], cwd: s.workingDirectory)
                if r == nil { failure = "Claude Code wasn't found" } else if r?.status != 0 {
                    failure = (r?.stderr.isEmpty == false ? r?.stderr : r?.stdout)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? "it failed"
                }
            } else {
                failure = "MindWheel doesn't know its Claude Code session"
            }
            if let failure {
                s.backgroundEcho.removeAll { $0 == text }
                s.chat.items.append(.init(role: .status, text: "Couldn’t send it to Claude Code: \(failure)"))
                remoteChanged(s)
            }
            backgroundChecked = .distantPast
        }
    }

    /// Stops a background session in Claude Code; its conversation stays.
    func stopBackground(_ s: WorkSession) {
        guard let b = s.background else { return }
        Task { @MainActor [weak self] in
            _ = await self?.engine.runClaudeCLI(["stop", b.id])
            self?.backgroundChecked = .distantPast
        }
    }
}

extension SessionHub {
    /// The user's answer to a session's `kb crew trust`: trusted, the session hears it and goes on.
    public func answerTrust(_ s: WorkSession, trust: Bool) throws {
        guard let ask = s.trustAsk else { return }
        if trust { try trustFolders(ask.folders) }
        s.trustAsk = nil
        save()
        crewChanged()
        remoteChanged(s)
        deliver(trust
                ? "The user trusted these folders in Claude Code: \(ask.folders.joined(separator: ", ")). `claude --bg` works there now; go on."
                : "The user didn't trust \(ask.folders.joined(separator: ", ")) in Claude Code. Don't start sessions there; say what that leaves undone.",
                to: s, from: ChatSender.app)
    }
}

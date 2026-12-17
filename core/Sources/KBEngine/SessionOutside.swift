import Foundation
import KBCore

/// Claude Code sessions the user started outside MindWheel, in a terminal, Claude desktop or another app, in one of
/// the projects' folders: they show beside the project's own sessions, to carry on here together with where they
/// were started, to take over, or to ignore. Which sources show is the user's choice (`OutsideSession.Origin.shown`).
extension WorkSession {
    /// It writes to the same transcript as the terminal or Claude desktop session it came from, which stays the
    /// user's: deleting it here never deletes that.
    var sharesTranscript: Bool {
        if let id = outsideID { return claudeSessionID == id }
        return startedIn != nil
    }
}

extension SessionHub {
    public static let outsideIgnoredKey = "outsideSessionsIgnored"
    public static let outsideCarriedKey = "outsideSessionsCarried"

    /// The ones the user chose to ignore: listed apart, and brought back from there.
    var outsideIgnored: Set<String> {
        get { Set(defaults.stringArray(forKey: Self.outsideIgnoredKey) ?? []) }
        set { defaults.set(newValue.sorted(), forKey: Self.outsideIgnoredKey) }
    }

    /// The ones carried on here (a session taken over has an id of its own after its first message).
    var outsideCarried: Set<String> {
        get { Set(defaults.stringArray(forKey: Self.outsideCarriedKey) ?? []) }
        set { defaults.set(newValue.sorted(), forKey: Self.outsideCarriedKey) }
    }

    public var outsideSources: Set<OutsideSession.Origin> {
        Set(OutsideSession.Origin.allCases.filter { $0.shown(defaults) })
    }

    public func setOutsideSource(_ origin: OutsideSession.Origin, shown: Bool) {
        defaults.set(shown, forKey: origin.shownKey)
        outsideChecked = .distantPast
        lookForOutsideSessions()
    }

    /// On the crew tick: every half minute reads the transcripts that changed, off the main thread; every few
    /// seconds brings in what was said where a shared session was started.
    func lookForOutsideSessions(now: Date = Date()) {
        followShared(now: now)
        guard !outsideChecking, now.timeIntervalSince(outsideChecked) > 30 else { return }
        loadIfNeeded()
        let sources = outsideSources
        guard !sources.isEmpty else {
            if !outside.isEmpty || !outsideHidden.isEmpty {
                outside = []
                outsideHidden = []
                outsideChanged()
            }
            return
        }
        outsideChecking = true
        outsideChecked = now
        let directory = claudeProjects
        let projects = engine.index.projects
        let known = outsideCarried.union(list.compactMap(\.claudeSessionID))
        let cache = outsideHeaders
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .utility) {
                OutsideSessions.scan(directory: directory, projects: projects, known: known, cache: cache, sources: sources, now: now)
            }.value
            guard let self else { return }
            outsideChecking = false
            outsideHeaders = result.cache
            // Carried on since the scan began: gone.
            let carried = outsideCarried.union(list.compactMap(\.claudeSessionID))
            let ignored = outsideIgnored
            let found = result.sessions.filter { !carried.contains($0.id) }
            let shown = found.filter { !ignored.contains($0.id) }
            let hidden = found.filter { ignored.contains($0.id) }
            guard shown != outside || hidden != outsideHidden else { return }
            outside = shown
            outsideHidden = hidden
            outsideChanged()
        }
    }

    public func outsideSession(_ id: String) -> OutsideSession? {
        outside.first { $0.id == id } ?? outsideHidden.first { $0.id == id }
    }

    /// Carries a found session on in MindWheel as a Build session with its conversation so far. Together: the same
    /// session, still open where it was started, each side seeing what the other said. Take over: MindWheel's own
    /// copy from the next message on, the original left as it was.
    @discardableResult
    public func continueOutside(_ o: OutsideSession, carry: OutsideSession.Carry = .together, show: Bool = true) -> WorkSession {
        if let s = list.first(where: { $0.claudeSessionID == o.id || $0.outsideID == o.id }) {
            if show { self.show(s) }
            return s
        }
        let s = newSession(title: o.title, project: o.project, show: false, space: .build,
                           workingDirectory: URL(fileURLWithPath: o.cwd))
        s.claudeSessionID = o.id
        s.outsideID = o.id
        s.startedIn = o.origin
        s.carry = carry
        readTranscript(s, from: ChatSender.outside(o.origin.label))
        outsideCarried.insert(o.id)
        outsideIgnored.remove(o.id)
        outside.removeAll { $0.id == o.id }
        outsideHidden.removeAll { $0.id == o.id }
        outsideChanged()
        save()
        crewChanged()
        if show { self.show(s) }
        return s
    }

    /// A MindWheel session the user opened in the terminal or Claude desktop: from now on it is shared, so what is
    /// written there shows here (as theirs, "From Terminal") and the next message here picks it up.
    public func shareOutside(_ s: WorkSession, in origin: OutsideSession.Origin) {
        guard s.background == nil, s.claudeSessionID != nil else { return }
        s.startedIn = origin
        s.carry = .together
        if let f = transcriptFile(s), let size = (try? FileManager.default.attributesOfItem(atPath: f.path))?[.size] as? NSNumber {
            s.transcriptRead = size.uint64Value
        }
        save()
        crewChanged()
        remoteChanged(s)
    }

    /// No longer shown with the project's sessions; listed under Ignored, where it can be brought back.
    public func ignoreOutside(_ id: String) {
        outsideIgnored.insert(id)
        if let o = outside.first(where: { $0.id == id }) {
            outside.removeAll { $0.id == id }
            outsideHidden.insert(o, at: 0)
            outsideChanged()
        }
    }

    public func showOutsideAgain(_ id: String) {
        outsideIgnored.remove(id)
        if let o = outsideHidden.first(where: { $0.id == id }) {
            outsideHidden.removeAll { $0.id == id }
            outside.append(o)
            outside.sort { $0.lastActive > $1.lastActive }
            outsideChanged()
        }
    }

    /// Shared sessions: what was said where they were started since the last look shows here too, and the next
    /// message here starts Claude again so it knows.
    func followShared(now: Date) {
        guard now.timeIntervalSince(sharedFollowed) > 3 else { return }
        sharedFollowed = now
        for s in list where s.carry == .together && s.sharesTranscript {
            guard let origin = s.startedIn else { continue }
            let before = s.chat.items.count
            if readTranscript(s, skipping: "sdk-cli", from: ChatSender.outside(origin.label)), s.chat.items.count > before {
                s.sharedStale = true
                save()
                crewChanged()
                remoteChanged(s)
            }
        }
    }
}

extension SessionHub {
    /// Tells the phones and the Windows app that the sessions found outside MindWheel changed.
    func outsideChanged() {
        let remote = engine.remote
        if !remote.connected.isEmpty || !remote.desktops.isEmpty { remote.broadcast("outside.changed", [:]) }
    }
}

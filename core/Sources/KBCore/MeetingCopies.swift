import Foundation

/// Copies of one meeting that a calendar importer wrote more than once: the event's id written differently
/// (URL-encoded, or with a suffix after an Outlook id's base64 padding), or a cancellation that came as a new event
/// ("Canceled: …"). The list shows one; `kb calendar import` merges the files. Mirrors `merge_duplicate_meetings`
/// in kb.py.
public enum MeetingCopies {
    /// One event however its id was written: `…AABA=`, `…AABA%3D`, `…AABA=X`, `…AABA=#2026-12-16` are the same.
    public static func calendarKey(_ id: String) -> String {
        var s = id.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        s = s.removingPercentEncoding ?? s
        if let hash = s.firstIndex(of: "#") { s = String(s[..<hash]) }
        if let lastPad = s.lastIndex(of: "=") { s = String(s[...lastPad]) }
        return s
    }

    /// A title without "Canceled:" and without numbers and punctuation.
    public static func titleKey(_ title: String) -> String {
        let t = title.replacingOccurrences(of: #"^\s*(?:cancell?ed|aflyst)\s*:\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
        return t.lowercased().replacingOccurrences(of: "[^a-zæøåäöü]+", with: " ", options: .regularExpression)
            .split(separator: " ").joined(separator: " ")
    }

    static func keys(_ e: KBEntry) -> [String] {
        var out: [String] = []
        if let id = e.field("calendar_id") { out.append("id|\(calendarKey(id))|\(e.date)") }
        let title = titleKey(e.field("calendar_title") ?? e.title)
        if !title.isEmpty, let start = e.field("start") { out.append("at|\(title)|\(e.date)|\(start)") }
        return out
    }

    /// Prepared or held beats scheduled and cancelled; between those, the newest file is the latest word.
    static func rank(_ e: KBEntry) -> Int {
        switch e.meetingStatus {
        case .cancelled, .scheduled: return 0
        case .prepared: return 3
        default: return 4
        }
    }

    static func modified(_ e: KBEntry) -> Date {
        (try? FileManager.default.attributesOfItem(atPath: e.url.path)[.modificationDate] as? Date) ?? .distantPast
    }

    /// The copies to leave out of lists: of each meeting written more than once, every scheduled or cancelled copy
    /// but the one furthest along (the original file when they're level). Copies with notes stay.
    public static func extras(in entries: [KBEntry]) -> Set<EntryID> {
        let meetings = entries.filter { $0.section == .meetings && $0.field("calendar_id") != nil }
        guard meetings.count > 1 else { return [] }
        var parent: [EntryID: EntryID] = [:]
        func find(_ i: EntryID) -> EntryID {
            var i = i
            while let p = parent[i], p != i { i = p }
            return i
        }
        var first: [String: EntryID] = [:]
        for e in meetings {
            parent[e.id] = e.id
            for k in keys(e) {
                if let f = first[k] { parent[find(e.id)] = find(f) } else { first[k] = e.id }
            }
        }
        let groups = Dictionary(grouping: meetings) { find($0.id) }
        var out: Set<EntryID> = []
        for copies in groups.values where copies.count > 1 {
            let keep = copies.max { a, b in
                (rank(a), modified(a), -a.id.stem.count) < (rank(b), modified(b), -b.id.stem.count)
            }!
            for e in copies where e.id != keep.id && [.scheduled, .cancelled].contains(e.meetingStatus) && !hasNotes(e) {
                out.insert(e.id)
            }
        }
        return out
    }

    static func hasNotes(_ e: KBEntry) -> Bool {
        ["Materials", "Suggested questions", "Questions", "Raw notes", "Summary"].contains {
            !(GoalBody.section($0, in: e.body) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}

import Foundation
import Testing
@testable import KBCore

@Suite struct MeetingCopiesTests {
    func meeting(_ stem: String, id: String, title: String = "Daily gift draw", start: String = "11:15", status: String = "scheduled", notes: String = "") -> KBEntry {
        let text = "---\ntitle: \"\(title)\"\ndate: 2026-12-16\nstatus: \(status)\nstart: \"\(start)\"\ncalendar_id: \"\(id)\"\n---\n\n## Raw notes\n\(notes)\n"
        let eid = EntryID(project: "app", section: .meetings, stem: stem)
        return KBEntry(id: eid, url: URL(fileURLWithPath: "/kb/app/meetings/\(stem).md"), text: text)
    }

    @Test func anIdWrittenDifferentlyIsTheSameEvent() {
        let base = "AAkBOQAICN9aPly5AAAuAAAAAB2EAxGqZhHNm8gAqgAvxFoNAMwahD920YRAhPJXzoDPz-4AAWHU2H8AABA="
        for written in [base.replacingOccurrences(of: "=", with: "%3D"), base + "X", base + "-16", base + "#2026-12-16", "\"\(base)\""] {
            #expect(MeetingCopies.calendarKey(written) == base)
        }
        #expect(MeetingCopies.calendarKey("google_20261216T101500Z") == "google_20261216T101500Z")
        #expect(MeetingCopies.titleKey("Canceled: Daily gift draw with Comet 🎁") == "daily gift draw with comet")
    }

    @Test func onlyOneCopyShowsAndOnesWithNotesStay() {
        let list = [
            meeting("2026-12-16-daily-gift-draw", id: "AAkB=", title: "Canceled: Daily gift draw", status: "cancelled"),
            meeting("2026-12-16-daily-gift-draw-2", id: "OTHER=X", status: "cancelled"),
            meeting("2026-12-16-daily-gift-draw-3", id: "OTHER=-16", status: "cancelled"),
            meeting("2026-12-16-daily-gift-draw-4", id: "AAkB%3D", status: "cancelled"),
            meeting("2026-12-16-refinement", id: "REF=", title: "Refinement", start: "14:30", status: "filed", notes: "Agreed."),
            meeting("2026-12-16-refinement-2", id: "REF%3D", title: "Refinement", start: "10:30", status: "cancelled"),
            meeting("2026-12-16-standup", id: "S1=", title: "Standup", start: "09:00"),
        ]
        let extras = MeetingCopies.extras(in: list)
        #expect(extras.map(\.stem).sorted() == ["2026-12-16-daily-gift-draw-2", "2026-12-16-daily-gift-draw-3",
                                                  "2026-12-16-daily-gift-draw-4", "2026-12-16-refinement-2"])
    }
}

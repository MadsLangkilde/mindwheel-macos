import KBCore
import SwiftUI

/// Ask conversations in Plan → Sessions: shown in the panes like a session, dragged beside, above or below another
/// pane, or out into a window of their own. A pane holds the conversation's list id (`link:ask:<id>`).
extension AppModel {
    static func askItem(_ conversationID: String) -> String { LinkedConversation.id(.ask, conversationID) }

    /// The Ask conversation a pane or window item stands for, or nil when it's something else.
    static func askConversationID(_ item: String?) -> String? {
        let prefix = askItem("")
        guard let item, item.hasPrefix(prefix), item.count > prefix.count else { return nil }
        return String(item.dropFirst(prefix.count))
    }

    /// The conversation behind `item`: the one open in the Ask window when it's that one, else a kept one, loaded once.
    func askConversation(item: String?) -> AskConversation? {
        guard let id = Self.askConversationID(item) else { return nil }
        if let open = askConversations.values.first(where: { $0.id == id }) { return open }
        if let open = askOpen[id] { return open }
        guard let r = askHistory.first(where: { $0.id == id }) else { return nil }
        let c = AskConversation(record: r)
        c.onChange = { [weak self] in self?.saveAsk($0) }
        askOpen[id] = c
        return c
    }

    func isAskItem(_ item: String?) -> Bool { askConversation(item: item) != nil }

    /// What Plan's panes and windows can show: a Plan session or an Ask conversation.
    func isPlanPaneItem(_ item: String?) -> Bool { session(item)?.space == .plan || isAskItem(item) }

    /// A new conversation in the same scope, shown where the old one was (a pane, or its own window).
    func newAskConversation(replacing item: String, inWindow: Bool) {
        guard let old = askConversation(item: item) else { return }
        let c = AskConversation(project: old.project, incognito: old.incognito)
        c.onChange = { [weak self] in self?.saveAsk($0) }
        askOpen[c.id] = c
        let new = Self.askItem(c.id)
        if inWindow {
            openSessionWindow(new)
        } else if let pane = planLayout.pane(showing: item) {
            planLayout.drop(new, on: pane.id, .replace)
            selectedSessionID = new
        } else {
            selectedSessionID = new
        }
    }
}

/// An Ask conversation in a pane or a window of its own.
struct AskPane: View {
    @Environment(AppModel.self) private var model
    let item: String
    var inWindow = false

    var body: some View {
        if let c = model.askConversation(item: item), let p = model.index.project(c.project) {
            AskView(conversation: c, project: p) { model.newAskConversation(replacing: item, inWindow: inWindow) }
                .id(c.id)
        } else {
            ListEmptyState(title: "Conversation Gone", systemImage: "questionmark.bubble",
                           message: "This Ask conversation was deleted, or its scope is gone.")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}

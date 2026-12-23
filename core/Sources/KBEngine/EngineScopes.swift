import Foundation
import KBCore

/// Lists that aren't knowledge, kept to the chosen scope (`ScopeFilter`): what a client asks for with `scope`, and
/// what the engine's own current scope shows for the desktop shells' chrome.
extension MindWheelEngine {
    /// The filter for a request's `scope`: absent shows everything, as it always did.
    public func scopeFilter(param p: JSONValue) -> ScopeFilter { ScopeFilter.of(index, param: p["scope"]?.string) }

    /// The filter for a scope chosen in the app (nil: everything).
    public func scopeFilter(_ scope: String?) -> ScopeFilter { ScopeFilter(index, scope: scope) }

    /// Sessions that need the user and show with `filter`, newest first, as `sessions.list` items.
    public func waitingSessionItems(_ filter: ScopeFilter) -> [JSONValue] {
        sessions.list.filter { !sessions.sessionArchived($0) && $0.needsYou && sessions.shows($0, filter) }
            .sorted { $0.updated > $1.updated }.map(sessionJSON)
    }
}

extension SessionHub {
    /// Whether `s` shows with `filter`: a Build session by its scope; a Plan session also when it has none or works on
    /// an entry the scope shows (`PlanSessions.shows`). The overview session of a project shows with that project.
    public func shows(_ s: WorkSession, _ filter: ScopeFilter) -> Bool {
        guard let visible = filter.visible else { return true }
        if s.space == .plan, s.role != .overseer {
            if s.project == nil { return true }
            return visible.contains(where: { PlanSessions.shows(project: s.project, about: s.about, in: $0, index: engine.index) })
        }
        return filter.shows(s.project)
    }
}

extension FactoryLoop {
    /// The factories that work in one of the scopes `filter` shows.
    public func relevant(_ filter: ScopeFilter) -> [Factory] {
        loadIfNeeded()
        return list.filter { filter.shows(any: $0.rules.scopes) }
    }

    /// The open questions of the factories `filter` shows.
    public func questionCount(_ filter: ScopeFilter) -> Int {
        relevant(filter).reduce(0) { $0 + ($1.run?.openQuestions.count ?? 0) }
    }
}

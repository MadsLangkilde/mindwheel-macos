import KBCore
import KBEngine

/// What the Mac's lists show of things that aren't knowledge while a scope is chosen (`ScopeFilter`): the same
/// test as the engine's for the phones.
extension AppModel {
    /// The chosen project's or scope's filter; All shows everything.
    var chosenScopeFilter: ScopeFilter { engine.scopeFilter(projectID) }

    /// The chosen scope, or nil when it shows everything: for lists that take a scope.
    var chosenScopeOrAll: String? { index.showsEverything(projectID) ? nil : projectID }

    /// The user's open pull requests in the chosen scope.
    var scopePullRequests: [PullRequest] {
        let filter = chosenScopeFilter
        return pullRequests?.prs.filter { filter.shows($0.scope) } ?? []
    }

    /// The chosen scope's pull requests with comments waiting.
    var scopePullRequestsNeedingAnswers: Int { scopePullRequests.filter { $0.openThreads > 0 }.count }

    /// What waits on the user in Plan and Build on the MindWheel the window shows when it isn't this Mac's, in the
    /// scope chosen there; nil while it shows this Mac's.
    var remoteWaiting: (plan: Int, build: Int)? {
        guard let id = selectedMindWheel else { return nil }
        guard let m = links.mindwheels[id] else { return (0, 0) }
        let filter = ScopeFilter(visible: remoteVisibleScopes(m))
        let waiting = m.sessions.filter { $0.needsYou && !$0.archived && filter.shows($0.scope) }
        let questions = m.factories.filter { filter.shows(any: $0.scopes.map(\.id)) }.reduce(0) { $0 + $1.questions.count }
        return (waiting.filter { $0.space == "plan" }.count, waiting.filter { $0.space != "plan" }.count + questions)
    }
}

import Foundation

/// What shows while a scope is chosen, for every list that isn't knowledge (sessions, factories, pull requests, test
/// builds, facts to approve, counts and badges): the scopes `KBIndex.visibleScopes` gives, or everything when the
/// chosen scope is the Overview that spans every scope (or none is chosen). One test, so the Mac, the phones and the
/// desktop shells show the same.
public struct ScopeFilter: Equatable, Sendable {
    /// nil: everything shows.
    public let visible: Set<String>?

    public init(visible: Set<String>?) { self.visible = visible }

    public init(_ index: KBIndex, scope: String?) { visible = index.visibleScopes(scope) }

    public static let everything = ScopeFilter(visible: nil)

    public var showsEverything: Bool { visible == nil }

    /// Something that belongs to one scope. Something of no scope shows only with everything, unless `unscoped`
    /// says it belongs everywhere (a Plan session started without a project).
    public func shows(_ scope: String?, unscoped: Bool = false) -> Bool {
        guard let visible else { return true }
        guard let scope, !scope.isEmpty else { return unscoped }
        return visible.contains(scope)
    }

    /// Something that works in several scopes (a factory): one of them shows.
    public func shows(any scopes: [String]) -> Bool {
        guard let visible else { return true }
        return scopes.contains(where: visible.contains)
    }

    /// A reminder, by the scope it names (`project`): one that names none, or one the knowledge base doesn't have any
    /// more, shows only with everything. Reminders are the user's own, so a scope never claims one it wasn't given.
    public func shows(_ reminder: Reminder) -> Bool { shows(reminder.project) }

    /// The same for every filter that shows the same: for answers kept per filter.
    public var key: String { visible.map { $0.sorted().joined(separator: ",") } ?? "*" }

    /// `scope` in a request: absent means the client wants everything (older phones, the "all" view); an id the
    /// knowledge base doesn't know shows nothing of other scopes but its own.
    public static func of(_ index: KBIndex, param scope: String?) -> ScopeFilter {
        guard let scope, !scope.isEmpty else { return .everything }
        guard index.project(scope) != nil else { return ScopeFilter(visible: [scope]) }
        return ScopeFilter(index, scope: scope)
    }
}

extension KBIndex {
    /// The scope a repository (by its name, as pull requests give it) belongs to: the first whose `remotes` name it.
    public func scope(ofRepo repo: String) -> String? {
        guard !repo.isEmpty else { return nil }
        return projects.first { p in p.remotes.contains { $0.components(separatedBy: "_git/").last == repo } }?.id
    }

    /// `shows[]` of a scope in `hello`: the scopes whose sessions, factories and builds show while it is chosen; nil
    /// for the one that shows everything (sent as `all: true`).
    public func scopeShows(_ scope: String) -> [String]? {
        visibleScopes(scope).map { v in projects.map(\.id).filter(v.contains) }
    }
}

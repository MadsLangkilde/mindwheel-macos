import AppKit
import KBCore
import KBEngine
import SwiftUI

extension AppModel {
    @discardableResult
    func saveProjects(_ drafts: [ProjectDraft]) async throws -> [(project: String, scopes: [String])] {
        try await engine.saveProjects(drafts)
    }

    func remoteProjectsChanged() { engine.projectsChanged() }

    /// Opens a new project's first scope that works in a location, and its scan form when asked.
    func openNewProject(_ made: (project: String, scopes: [String]), scan: Bool) {
        let scopes = made.scopes.compactMap { index.project($0) }
        let located = scopes.filter { !$0.wide && !$0.paths.isEmpty }
        guard let first = located.first ?? scopes.first else { return }
        selectProject(first.id)
        selectSidebar(.project)
        projectPane = scan && !located.isEmpty ? .newScan(located.map(\.id)) : .home
    }
}

/// Every product with its projects and scopes, to set up a new one or change one. The sidebar splits each product into
/// pages: the product itself, its projects, its scopes and one page per scope.
struct ProjectsSheet: View {
    enum Start: Equatable {
        case current
        case new
        case project(String, addLocation: Bool)
        /// The product with a new scope, for one that shows several projects.
        case newScope(String)
    }

    /// One page of the sheet, for the product under the given key.
    enum Page: Hashable {
        case product(String)
        case projects(String)
        case scopes(String)
        case scope(String, UUID)
        /// A scope being set up, kept aside until the user adds it.
        case newScope(String)

        var key: String {
            switch self {
            case .product(let k), .projects(let k), .scopes(let k), .scope(let k, _), .newScope(let k): k
            }
        }

        /// One step up the path: a scope to Scopes, Scopes or Projects to the product.
        var parent: Page? {
            switch self {
            case .product: nil
            case .projects(let k), .scopes(let k): .product(k)
            case .scope(let k, _), .newScope(let k): .scopes(k)
            }
        }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let start: Start
    @State private var registry = Registry()
    @State private var drafts: [String: ProjectDraft] = [:]
    @State private var originals: [String: ProjectDraft] = [:]
    @State private var order: [String] = []
    @State private var page: Page?
    /// Per product, the scope being set up: not in its list until the user adds it, and only gone when the sheet closes
    /// or the user discards it, so Add Scope brings it back as it was left.
    @State private var pending: [String: ProjectDraft.Scope] = [:]
    @State private var loaded = false
    @State private var expanded: Set<String> = []
    @State private var scopesFolded: Set<String> = []
    @State private var scanAfter = true
    @State private var saving = false
    @State private var error: String?
    @State private var confirmCancel = false
    /// A new project's instance by its key, when it isn't the open one.
    @State private var targets: [String: String] = [:]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                sidebar.frame(width: 240)
                Divider()
                detail.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            Divider()
            footer
        }
        .frame(minWidth: 780, idealWidth: 900, minHeight: 540, idealHeight: 680)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            load()
        }
        .onChange(of: page) { _, new in
            if let key = new?.key { expanded.insert(key) }
        }
        .confirmationDialog("Discard your changes to projects?", isPresented: $confirmCancel) {
            Button("Discard Changes", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) {}
        }
    }

    private var changed: [String] { order.filter { drafts[$0] != originals[$0] } }

    private func go(_ new: Page?) {
        guard let new, new != page else { return }
        page = new
    }

    /// The scope being set up for the product, made when there is none.
    private func openNewScope(_ key: String) {
        if pending[key] == nil, let made = drafts[key]?.makeScope() { pending[key] = made }
        go(.newScope(key))
    }

    /// The product with the scope being set up added, to check before adding it.
    private func withPending(_ key: String) -> ProjectDraft? {
        guard var d = drafts[key], let s = pending[key] else { return nil }
        d.add(s)
        return d
    }

    private var addingScope: String? {
        if case .newScope(let key)? = page, pending[key] != nil { return key }
        return nil
    }

    private func binding(_ key: String) -> Binding<ProjectDraft> {
        Binding(get: { drafts[key] ?? ProjectDraft() }, set: { drafts[key] = $0 })
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(selection: Binding(get: { page }, set: { go($0) })) {
                Section("Products") {
                    ForEach(order, id: \.self) { key in
                        if let d = drafts[key] { productItem(key, d) }
                    }
                }
            }
            .listStyle(.sidebar)
            Divider()
            Button {
                addProduct()
            } label: {
                Label("New Product", systemImage: "plus")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .padding(12)
        }
    }

    private func productItem(_ key: String, _ d: ProjectDraft) -> some View {
        DisclosureGroup(isExpanded: Binding(get: { expanded.contains(key) },
                                            set: { if $0 { expanded.insert(key) } else { expanded.remove(key) } })) {
            Label("Projects", systemImage: "folder")
                .badge(d.locations.count)
                .tag(Page.projects(key))
            DisclosureGroup(isExpanded: Binding(get: { !scopesFolded.contains(key) },
                                                set: { if $0 { scopesFolded.remove(key) } else { scopesFolded.insert(key) } })) {
                ForEach(Self.ordered(d.scopes)) { s in
                    HStack(spacing: 4) {
                        Label(s.title.isEmpty ? "New scope" : s.title, systemImage: Self.symbol(s))
                        if s.existing == nil {
                            Circle().fill(.green).frame(width: 6, height: 6).help("New, added on Save")
                        }
                    }
                    .tag(Page.scope(key, s.id))
                }
            } label: {
                Label("Scopes", systemImage: "scope")
                    .badge(d.scopes.count)
                    .tag(Page.scopes(key))
            }
        } label: {
            HStack(spacing: 4) {
                Text(d.title.isEmpty ? "New product" : d.title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(d.title.isEmpty ? .secondary : .primary)
                if drafts[key] != originals[key] {
                    Circle().fill(Color.accentColor).frame(width: 6, height: 6).help("Changed, not saved yet")
                }
            }
            .tag(Page.product(key))
        }
    }

    /// How many of the product's projects a scope covers, by working in them or showing their scopes.
    static func reach(_ s: ProjectDraft.Scope) -> Int { s.paths.count + s.includes.count }

    /// Project-wide first, then each project's own scope, then the scopes that show several.
    static func ordered(_ scopes: [ProjectDraft.Scope]) -> [ProjectDraft.Scope] {
        scopes.filter(\.wide) + scopes.filter { !$0.wide && reach($0) <= 1 } + scopes.filter { !$0.wide && reach($0) > 1 }
    }

    static func name(for url: URL) -> String {
        let n = url.lastPathComponent
        return n.prefix(1).uppercased() + n.dropFirst()
    }

    static func symbol(_ s: ProjectDraft.Scope) -> String {
        s.wide ? "square.stack.3d.up" : reach(s) > 1 ? "square.on.square" : "folder"
    }

    static func kind(_ s: ProjectDraft.Scope) -> String {
        s.wide ? "Project-wide" : reach(s) > 1 ? "Several projects" : reach(s) == 1 ? "One project" : "No project yet"
    }

    static func kindColor(_ s: ProjectDraft.Scope) -> Color {
        s.wide ? .accentColor : reach(s) > 1 ? .purple : reach(s) == 1 ? .secondary : .orange
    }

    // MARK: Detail

    @ViewBuilder
    private var detail: some View {
        if let page, let d = drafts[page.key] {
            let key = page.key
            VStack(spacing: 0) {
                pathBar(page, d)
                Divider()
                if d.isNew, model.instances.instances.count > 1, case .product = page {
                    instancePicker(key)
                    Divider()
                }
                Group {
                    switch page {
                    case .product:
                        ProductPage(draft: binding(key), registry: registry, show: { go($0(key)) })
                    case .projects:
                        ProjectsPage(draft: binding(key), scanAfter: $scanAfter, show: { go($0(key)) })
                    case .scopes:
                        ScopesPage(draft: binding(key), show: { go(.scope(key, $0)) }, addNew: { openNewScope(key) })
                    case .scope(_, let id):
                        if let i = d.scopes.firstIndex(where: { $0.id == id }) {
                            ScopeEditor(draft: binding(key),
                                        scope: Binding(get: { drafts[key]?.scopes[safe: i] ?? d.scopes[i] },
                                                       set: { new in if drafts[key]?.scopes.indices.contains(i) == true { drafts[key]?.scopes[i] = new } }),
                                        registry: registry, entries: entries(of: d.scopes[i]), pending: false,
                                        remove: {
                                            drafts[key]?.removeScope(id)
                                            go(.scopes(key))
                                        })
                                .id(id)
                        } else {
                            ScopesPage(draft: binding(key), show: { go(.scope(key, $0)) }, addNew: { openNewScope(key) })
                        }
                    case .newScope:
                        if let s = pending[key] {
                            ScopeEditor(draft: binding(key),
                                        scope: Binding(get: { pending[key] ?? s }, set: { pending[key] = $0 }),
                                        registry: registry, entries: 0, pending: true,
                                        remove: {
                                            pending[key] = nil
                                            go(.scopes(key))
                                        })
                                .id(s.id)
                        } else {
                            ScopesPage(draft: binding(key), show: { go(.scope(key, $0)) }, addNew: { openNewScope(key) })
                        }
                    }
                }
                .id(key)
            }
        } else {
            ListEmptyState(title: "Products", systemImage: "square.stack.3d.up",
                           message: "A product, such as Acme App, holds projects (the folders its code is in, each with a scope of its own) and scopes that show several projects together, such as Mobile for Android and iOS.") {
                Button("New Product") { addProduct() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    /// Back up one step, and where the page sits: the product, then Projects or Scopes, then the scope. Each step but the
    /// last opens.
    private func pathBar(_ page: Page, _ d: ProjectDraft) -> some View {
        let key = page.key
        var steps: [(title: String, to: Page)] = [(d.title.isEmpty ? "New product" : d.title, .product(key))]
        switch page {
        case .product: break
        case .projects: steps.append(("Projects", .projects(key)))
        case .scopes: steps.append(("Scopes", .scopes(key)))
        case .scope(_, let id):
            steps.append(("Scopes", .scopes(key)))
            if let s = d.scopes.first(where: { $0.id == id }) { steps.append((s.title.isEmpty ? "New scope" : s.title, page)) }
        case .newScope:
            steps.append(("Scopes", .scopes(key)))
            steps.append(((pending[key]?.title).flatMap { $0.isEmpty ? nil : $0 } ?? "New scope", page))
        }
        let up = page.parent
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Button { go(up) } label: { Label("Back", systemImage: "chevron.left") }
                .disabled(up == nil)
                .keyboardShortcut("[", modifiers: .command)
                .help(up == nil ? "" : "Up to \(steps[steps.count - 2].title) (⌘[)")
            ChipRow(spacing: 4) {
                ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                    HStack(spacing: 4) {
                        if i > 0 { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }
                        if i == steps.count - 1 {
                            Text(step.title).font(.callout.weight(.semibold))
                        } else {
                            Button(step.title) { go(step.to) }
                                .buttonStyle(.link)
                                .font(.callout)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }

    private func entries(of s: ProjectDraft.Scope?) -> Int {
        guard let id = s?.existing else { return 0 }
        return model.index.entries.values.filter { $0.project == id }.count
    }

    private func instancePicker(_ key: String) -> some View {
        AdaptiveCardLayout(spacing: 10, stackedSpacing: 6, minInfoWidth: 220) {
            Text(targets[key] == nil ? "Goes into \(model.instance.name), the open instance."
                 : "Goes into \(model.instances.instance(targets[key]!)?.name ?? "another instance"). Switch to it to work on it.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker("Instance", selection: Binding(get: { targets[key] ?? model.instance.id },
                                                  set: { targets[key] = $0 == model.instance.id ? nil : $0 })) {
                ForEach(model.instances.instances) { Text($0.name).tag($0.id) }
            }
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var footer: some View {
        let adding = addingScope
        let problem = adding.flatMap { withPending($0) }.flatMap { $0.problem(in: registry) }
            ?? page.flatMap { drafts[$0.key] }.flatMap { $0.problem(in: registry) }
            ?? changed.lazy.compactMap { k in drafts[k]?.problem(in: registry).map { "\(drafts[k]?.title ?? ""): \($0)" } }.first
        return HStack(alignment: .center, spacing: 10) {
            if let message = error ?? problem {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if saving { ProgressView().controlSize(.small) }
            Button("Cancel") {
                if changed.isEmpty { dismiss() } else { confirmCancel = true }
            }
            .keyboardShortcut(.cancelAction)
            Button(saveTitle) { save() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled((changed.isEmpty && adding == nil) || saving || problem != nil
                          || changed.contains { drafts[$0]?.problem(in: registry) != nil })
        }
        .padding(12)
    }

    private var saveTitle: String {
        if addingScope != nil { return "Add Scope" }
        let c = changed
        if c.count == 1, drafts[c[0]]?.isNew == true { return "Add Product" }
        return "Save"
    }

    private func addProduct() {
        let key = "new:\(UUID().uuidString)"
        drafts[key] = ProjectDraft()
        order.append(key)
        go(.product(key))
    }

    private func load() {
        do {
            registry = try Registry.load(KBLayout.home(root: model.rootURL).appendingPathComponent("kb.json"))
        } catch {
            registry = Registry()
        }
        for p in registry.projects {
            guard let d = ProjectDraft(project: p.id, registry: registry) else { continue }
            drafts[p.id] = d
            originals[p.id] = d
            order.append(p.id)
        }
        switch start {
        case .new:
            addProduct()
        case .project(let id, let addLocation):
            if let key = drafts[id] != nil ? id : order.first {
                page = addLocation ? .projects(key) : .product(key)
            }
        case .newScope(let id):
            if let key = drafts[id] != nil ? id : order.first { openNewScope(key) }
        case .current:
            if let key = model.selectedGroup?.id ?? order.first { page = .product(key) }
            if order.isEmpty { addProduct() }
        }
        if let key = page?.key { expanded.insert(key) }
    }

    private func save() {
        if let key = addingScope, let s = pending[key] {
            drafts[key]?.add(s)
            pending[key] = nil
            page = .scope(key, s.id)
        }
        let keys = changed
        let elsewhere = keys.filter { targets[$0] != nil && drafts[$0]?.isNew == true }
        let list = keys.filter { !elsewhere.contains($0) }.compactMap { drafts[$0] }
        let newOnes = list.filter(\.isNew).count
        saving = true
        error = nil
        Task {
            do {
                var placed: [String] = []
                for key in elsewhere {
                    guard let d = drafts[key], let id = targets[key], let target = model.instances.instance(id) else { continue }
                    _ = try model.engine.addProject(d, to: target)
                    placed.append("\(d.title) to \(target.name)")
                    originals[key] = d
                }
                let made = list.isEmpty ? [] : try await model.saveProjects(list)
                saving = false
                dismiss()
                if !placed.isEmpty {
                    model.notice = "Added " + placed.joined(separator: " and ") + "."
                } else if newOnes == 1, let last = made.last, list.last?.isNew == true {
                    model.openNewProject(last, scan: scanAfter)
                } else {
                    model.notice = "Saved \(list.count == 1 ? list[0].title : "\(list.count) products")."
                }
            } catch {
                saving = false
                self.error = error.localizedDescription
                if let r = try? Registry.load(KBLayout.home(root: model.rootURL).appendingPathComponent("kb.json")) { registry = r }
            }
        }
    }
}

/// A page's button to the next page while a new product is set up.
private struct NextPageButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Section {
            HStack {
                Spacer(minLength: 0)
                Button(action: action) { Label(title, systemImage: "arrow.right") }
            }
        }
    }
}

/// The product's name and id, with what it holds.
private struct ProductPage: View {
    @Binding var draft: ProjectDraft
    let registry: Registry
    let show: ((String) -> ProjectsSheet.Page) -> Void

    var body: some View {
        Form {
            Section {
                TextField("Name", text: Binding(get: { draft.title }, set: { draft.setTitle($0, in: registry) }), prompt: Text("e.g. Acme App"))
                if draft.isNew {
                    TextField("Id", text: Binding(get: { draft.newID }, set: { draft.setID($0) }), prompt: Text("made from the name"))
                        .font(.body.monospaced())
                        .help("The product's id in the knowledge base. It can't change later.")
                } else {
                    LabeledContent("Id") { Text(draft.id).font(.body.monospaced()).textSelection(.enabled) }
                }
            } header: {
                Text(draft.isNew ? "New product" : "Product")
            } footer: {
                Text("A product, such as Acme App, holds projects (the folders its code is in) and scopes, which decide what you see and work on together.")
                    .foregroundStyle(.secondary)
            }
            if draft.isNew {
                NextPageButton(title: "Next: Projects") { show(ProjectsSheet.Page.projects) }
            } else {
                Section("Holds") {
                    PageLink(title: "Projects", detail: count(draft.locations.count, "project"), systemImage: "folder") {
                        show(ProjectsSheet.Page.projects)
                    }
                    PageLink(title: "Scopes", detail: count(draft.scopes.count, "scope"), systemImage: "scope") {
                        show(ProjectsSheet.Page.scopes)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .multilineTextAlignment(.leading)
    }

    private func count(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }
}

/// A row that opens another page of the sheet.
private struct PageLink: View {
    let title: String
    let detail: String
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage).foregroundStyle(.secondary).frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    if !detail.isEmpty {
                        Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The folders the product's code is in, each a project with its own scope.
private struct ProjectsPage: View {
    @Environment(AppModel.self) private var model
    @Binding var draft: ProjectDraft
    @Binding var scanAfter: Bool
    let show: ((String) -> ProjectsSheet.Page) -> Void

    var body: some View {
        Form {
            Section {
                if draft.locations.isEmpty {
                    Text(draft.isNew ? "Choose at least one folder with code. Each becomes a project." : "No projects yet.")
                        .foregroundStyle(.secondary)
                }
                ForEach(draft.locations) { loc in
                    LocationRow(location: loc,
                                name: Binding(get: { draft.locations.first { $0.id == loc.id }?.name ?? "" },
                                              set: { draft.renameLocation(loc.id, to: $0) }),
                                change: {
                                    if let url = model.chooseFolders(message: "Where is \(loc.name)?", multiple: false).first {
                                        draft.moveLocation(loc.id, to: url.path)
                                    }
                                },
                                remove: { draft.removeLocation(loc.id) })
                }
            } header: {
                Text("Projects")
            } footer: {
                Text("The folders on this Mac the code is in, usually one repository each. Each is a project with a scope of its own, to see only that project. A session started in a folder works in the scopes that work there, and a folder's knowledgebase/ shows in MindWheel right away.")
                    .foregroundStyle(.secondary)
            }
            Section("Add a project") {
                AddLocationChoices(product: draft.title.isEmpty ? "the product" : draft.title) { path, name in
                    draft.addLocation(path: path, name: name, withScope: true)
                }
            }
            if draft.isNew {
                Section {
                    Toggle("Scan the projects for knowledge next", isOn: $scanAfter)
                } footer: {
                    Text("Opens the scan form after saving. You pick what to look for, and tick what goes into the knowledge base.")
                        .foregroundStyle(.secondary)
                }
                NextPageButton(title: "Next: Scopes") { show(ProjectsSheet.Page.scopes) }
            }
        }
        .formStyle(.grouped)
        .multilineTextAlignment(.leading)
    }
}

/// Every scope of the product, each opening its own page, and the way to add one.
private struct ScopesPage: View {
    @Environment(AppModel.self) private var model
    @Binding var draft: ProjectDraft
    let show: (UUID) -> Void
    let addNew: () -> Void

    var body: some View {
        Form {
            Section {
                ForEach(ProjectsSheet.ordered(draft.scopes)) { s in
                    PageLink(title: s.title.isEmpty ? "New scope" : s.title, detail: detail(s), systemImage: ProjectsSheet.symbol(s)) {
                        show(s.id)
                    }
                }
            } header: {
                Text("Scopes")
            } footer: {
                Text("A scope shows what you see and work on. Every project has its own, and the project-wide one shows all of them.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Button(action: addNew) {
                    Label("Add Scope", systemImage: "plus")
                }
            } footer: {
                Text("A new scope shows several projects together, such as Mobile for Android and iOS. You pick its projects on its page; it needs at least one before it can be saved.")
                    .foregroundStyle(.secondary)
            }
            if !draft.removed.isEmpty {
                Section("Deleted on Save") {
                    ForEach(draft.removedTitles, id: \.id) { r in
                        AdaptiveCardLayout(spacing: 10, minInfoWidth: 200) {
                            Image(systemName: "trash").foregroundStyle(.red)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.title).strikethrough()
                                let n = model.index.entries.values.filter { $0.project == r.id }.count
                                Text(n == 0 ? "No entries live in it." : "Its \(n) entries move to \(r.moveTo).")
                                    .font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Button("Keep") { draft.restoreScope(r.id) }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .multilineTextAlignment(.leading)
    }

    private func detail(_ s: ProjectDraft.Scope) -> String {
        var parts = [ProjectsSheet.kind(s)]
        if s.existing == nil { parts.append("new, not saved yet") }
        if !s.wide {
            let names = draft.locations.filter { s.paths.contains($0.path) }.map { $0.name.isEmpty ? ($0.path as NSString).lastPathComponent : $0.name }
            if !names.isEmpty { parts.append("works in " + names.joined(separator: ", ")) }
        }
        return parts.joined(separator: " · ")
    }
}


/// The two ways to add a project: a folder already on this Mac, or a git repository cloned into a folder picked here.
private struct AddLocationChoices: View {
    @Environment(AppModel.self) private var model
    let product: String
    let add: (_ path: String, _ name: String) -> Void
    @State private var cloning = false
    @State private var url = ""
    @State private var parent = ""
    @State private var folder = ""
    @State private var running = false
    @State private var problem: String?
    /// The server wanted a sign-in: which one, to offer the ways in.
    @State private var signIn: CloneSignInNeeded?
    @State private var username = ""
    @State private var token = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ChipRow(spacing: 10) {
                Button {
                    for url in model.chooseFolders(message: "Choose the folders \(product)'s code is in", multiple: true) {
                        add(url.path, ProjectsSheet.name(for: url))
                    }
                } label: { Label("Choose Folder on This Mac…", systemImage: "folder.badge.plus") }
                Button { cloning.toggle() } label: { Label("Clone from Git…", systemImage: "arrow.down.circle") }
                    .disabled(running)
            }
            if cloning { cloneForm }
        }
    }

    private var guessed: String { GitClone.folderName(url) ?? "" }

    private var cloneForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Git URL", text: $url, prompt: Text("https://github.com/owner/repo.git"))
                .textFieldStyle(.roundedBorder)
                .disabled(running)
            AdaptiveCardLayout(spacing: 8, stackedSpacing: 6, minInfoWidth: 200) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Into").font(.caption).foregroundStyle(.secondary)
                    Text(parent.isEmpty ? "Choose a folder" : parent)
                        .font(.callout.monospaced())
                        .foregroundStyle(parent.isEmpty ? .secondary : .primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button("Choose…") {
                    if let picked = model.chooseFolders(message: "Choose the folder to clone into", multiple: false).first {
                        parent = Registry.tildePath(picked.path, home: NSHomeDirectory())
                    }
                }
                .disabled(running)
            }
            TextField("Folder name", text: $folder, prompt: Text(guessed.isEmpty ? "named after the repository" : guessed))
                .textFieldStyle(.roundedBorder)
                .disabled(running)
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let signIn { signInPanel(signIn) }
            ChipRow(spacing: 8) {
                Button {
                    clone()
                } label: {
                    if running {
                        HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Cloning…") }
                    } else {
                        Text("Clone and Add")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(running || !GitClone.isRemote(url) || parent.isEmpty)
                Button("Cancel") { cloning = false; problem = nil; signIn = nil; token = "" }
                    .buttonStyle(.borderless)
                    .disabled(running)
            }
            Text("MindWheel clones it with git on this Mac and adds the folder as a project. It uses your git sign-in, or the GitHub or Azure CLI's when you're signed in there.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .onAppear { if parent.isEmpty { parent = Self.defaultParent } }
    }

    /// ~/projects when there is one, else the home folder.
    static var defaultParent: String {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: NSHomeDirectory() + "/projects", isDirectory: &dir) && dir.boolValue ? "~/projects" : "~"
    }

    /// Ways in when the server wants a sign-in: the GitHub or Azure CLI's sign-in where it applies, or a user name and
    /// access token, which git keeps for later pulls.
    @ViewBuilder private func signInPanel(_ need: CloneSignInNeeded) -> some View {
        let host = need.host
        VStack(alignment: .leading, spacing: 8) {
            switch host {
            case .github?:
                ChipRow(spacing: 8) {
                    Button { model.runInTerminal(["gh auth login --hostname github.com --git-protocol https --web"], name: "github-sign-in") } label: {
                        Label("Sign In with GitHub…", systemImage: "person.badge.key")
                    }
                    Button("Try Again") { clone() }.disabled(running)
                }
                Text("Signs the GitHub CLI in from Terminal, in your browser. Then Try Again. Needs the GitHub CLI (brew install gh).")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .azureDevOps?:
                ChipRow(spacing: 8) {
                    Button { model.startAzureLogin() } label: { Label("Sign In with Azure…", systemImage: "person.badge.key") }
                        .disabled(model.azureSignIn.isWaiting)
                    Button("Try Again") { clone() }.disabled(running)
                }
                Text(model.azureSignIn.isWaiting ? "Finish signing in in your browser, then Try Again."
                     : "Signs the Azure CLI in, in your browser. Then Try Again.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            default:
                EmptyView()
            }
            Text(host == .github || host?.isAzure == true ? "Or use an access token" : "Sign in with an access token")
                .font(.callout.weight(.medium))
            TextField("User name", text: $username, prompt: Text(host?.isAzure == true ? "any name" : "your user name"))
                .textFieldStyle(.roundedBorder)
            SecureField("Access token or password", text: $token)
                .textFieldStyle(.roundedBorder)
            ChipRow(spacing: 8) {
                Button("Clone with Token") { clone() }
                    .disabled(running || token.trimmingCharacters(in: .whitespaces).isEmpty)
                if let page = host?.tokenPage, let link = URL(string: page) {
                    Link("Make a Token…", destination: link)
                }
            }
            Text((host?.tokenHint ?? "") + " Git keeps it in your keychain for later pulls.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
    }

    private func clone() {
        running = true
        problem = nil
        let name = folder.trimmingCharacters(in: .whitespaces)
        let secret = token.trimmingCharacters(in: .whitespaces)
        Task {
            do {
                let made = try await model.engine.cloneRepository(url: url, into: parent, name: name.isEmpty ? nil : name,
                                                                  username: secret.isEmpty ? nil : username, token: secret.isEmpty ? nil : secret)
                running = false
                guard let path = made["path"]?.string else { return }
                let full = (path as NSString).expandingTildeInPath
                add(full, ProjectsSheet.name(for: URL(fileURLWithPath: full)))
                url = ""
                folder = ""
                token = ""
                signIn = nil
                cloning = false
            } catch let need as CloneSignInNeeded {
                running = false
                signIn = need
                problem = need.localizedDescription
            } catch {
                running = false
                problem = error.localizedDescription
            }
        }
    }
}

private struct LocationRow: View {
    let location: ProjectDraft.Location
    @Binding var name: String
    let change: () -> Void
    let remove: () -> Void

    var body: some View {
        let repo = ScopeRepo.of(paths: [location.path])
        let expanded = (location.path as NSString).expandingTildeInPath
        let exists = FileManager.default.fileExists(atPath: expanded)
        AdaptiveCardLayout(spacing: 10, minInfoWidth: 220) {
            Image(systemName: "folder").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                TextField("Name", text: $name, prompt: Text("e.g. Android app"))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                Text(location.path)
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                ChipRow(spacing: 6) {
                    if !exists {
                        Chip(text: "Not on this Mac", color: .orange, systemImage: "exclamationmark.triangle")
                    } else if !ScopeRepo.isRepository(URL(fileURLWithPath: expanded)) {
                        Chip(text: "Not a git repository", color: .secondary, systemImage: "folder")
                    }
                    if repo.hasTeamFolder {
                        Chip(text: "knowledgebase/ · \(repo.teamEntries) entries", color: .green, systemImage: "checkmark.circle.fill")
                    }
                }
            }
            HStack(spacing: 6) {
                Button("Change…", action: change)
                Button(role: .destructive, action: remove) { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .help("Remove this location. Its folder stays where it is.")
            }
        }
        .padding(.vertical, 2)
    }
}

/// One scope of the product, on a page of its own: its name, where it works, what else it shows, and what it learns from.
private struct ScopeEditor: View {
    @Binding var draft: ProjectDraft
    @Binding var scope: ProjectDraft.Scope
    let registry: Registry
    let entries: Int
    /// Being set up: not in the product's list until Add Scope.
    let pending: Bool
    let remove: () -> Void

    var body: some View {
        let s = scope
        let scope = $scope
        let others = draft.scopes.filter { $0.id != s.id && !$0.wide }
        let elsewhere = registry.scopes.filter { $0.project != draft.existing }
        Form {
            Section {
                TextField("Title", text: scope.title, prompt: Text(s.wide ? "Overview" : "e.g. Android"))
                if s.existing == nil {
                    TextField("Id", text: scope.newID, prompt: Text("made from the title"))
                        .font(.body.monospaced())
                        .help("The scope's folder id. It can't change later.")
                } else if let id = s.existing {
                    LabeledContent("Id") { Text(id).font(.body.monospaced()).textSelection(.enabled) }
                }
            } header: {
                ChipRow(spacing: 6) {
                    Text(s.title.isEmpty ? "New scope" : s.title)
                    Chip(text: ProjectsSheet.kind(s), color: ProjectsSheet.kindColor(s))
                    if pending { Chip(text: "New, added with Add Scope", color: .green) }
                    else if s.existing == nil { Chip(text: "New, not saved yet", color: .green) }
                }
            }

            Section {
                if s.wide {
                    Text("Every project in \(draft.title.isEmpty ? "the product" : draft.title)")
                } else if draft.locations.isEmpty {
                    Text("Add a project first, under Projects.").foregroundStyle(.secondary)
                } else {
                    ChipRow(spacing: 6) {
                        ForEach(draft.locations) { loc in
                            ToggleChip(title: loc.name.isEmpty ? (loc.path as NSString).lastPathComponent : loc.name,
                                       isOn: Binding(get: { s.paths.contains(loc.path) },
                                                     set: { on in
                                                         scope.wrappedValue.paths.removeAll { $0 == loc.path }
                                                         if on { scope.wrappedValue.paths.append(loc.path) }
                                                     }))
                        }
                    }
                }
            } header: {
                Text("Works in")
            } footer: {
                Text(s.existing == nil && !s.wide && ProjectsSheet.reach(s) == 0
                     ? "Pick at least one project here or under Also shows. The scope can't be saved without one."
                     : "The folders its sessions work in.")
                    .foregroundStyle(s.existing == nil && !s.wide && ProjectsSheet.reach(s) == 0 ? .orange : .secondary)
            }

            if !s.wide, !others.isEmpty {
                Section {
                    ChipRow(spacing: 6) {
                        ForEach(others) { o in
                            ToggleChip(title: o.title.isEmpty ? "Untitled" : o.title,
                                       isOn: Binding(get: { s.includes.contains(o.id) },
                                                     set: { on in
                                                         scope.wrappedValue.includes.removeAll { $0 == o.id }
                                                         if on { scope.wrappedValue.includes.append(o.id) }
                                                     }))
                        }
                    }
                } header: {
                    Text("Also shows")
                } footer: {
                    Text("Worked on together: its sessions can change these scopes' code, and their entries and work items show here too.")
                        .foregroundStyle(.secondary)
                }
            }

            if !elsewhere.isEmpty {
                Section {
                    ChipRow(spacing: 6) {
                        ForEach(elsewhere) { o in
                            let project = registry.projects.first { $0.id == o.project }?.title ?? o.project
                            ToggleChip(title: "\(o.title) · \(project)",
                                       isOn: Binding(get: { s.related.contains(o.id) },
                                                     set: { on in
                                                         scope.wrappedValue.related.removeAll { $0 == o.id }
                                                         if on { scope.wrappedValue.related.append(o.id) }
                                                     }))
                        }
                    }
                } header: {
                    Text("Knowledge from other products")
                } footer: {
                    Label("Read only: sessions learn from their code and knowledge, but never change it.", systemImage: "eye")
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                TextField("Git remotes", text: scope.remotes, prompt: Text("_git/app: part of the origin URL, comma separated"))
            } header: {
                Text("Clones elsewhere")
            } footer: {
                Text("Finds this scope for a clone of its repository somewhere else on the Mac.").foregroundStyle(.secondary)
            }

            if pending {
                Section {
                    Button("Discard New Scope", role: .destructive, action: remove)
                } footer: {
                    Text("Add Scope, below, adds it to the product and saves. Until then it isn't in the list; leave this page and Add Scope brings it back as you left it, until the window closes.")
                        .foregroundStyle(.secondary)
                }
            } else if !s.wide {
                Section {
                    ChipRow(spacing: 10) {
                        Button("Make Project-Wide") { draft.makeWide(s.id) }
                            .help("The project-wide scope shows everything in the product.")
                        Button(s.existing == nil ? "Discard New Scope" : "Remove Scope", role: .destructive, action: remove)
                    }
                } footer: {
                    Text(s.existing == nil ? "It was never saved, so discarding drops it at once; it doesn't wait under Deleted on Save."
                         : entries == 0 ? "Removing deletes the scope on Save." : "Removing deletes the scope on Save, and its \(entries) entries move to the project-wide scope.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .multilineTextAlignment(.leading)
    }
}


/// A pill that is on or off, for picking several things in a wrapping row.
struct ToggleChip: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                Text(title)
            }
            .font(.callout)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .foregroundStyle(isOn ? Color.accentColor : .primary)
            .background(isOn ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.1), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

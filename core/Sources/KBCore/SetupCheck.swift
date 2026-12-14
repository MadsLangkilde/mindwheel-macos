import Foundation

/// What `kb doctor --json` found: each check with its fix. Settings → About and the setup's first step show it.
public struct SetupCheck: Equatable, Sendable {
    public struct Item: Equatable, Sendable, Decodable, Identifiable {
        public enum Status: String, Sendable, Decodable { case ok, warn, fail }

        public var id: String
        public var title: String
        public var status: Status
        public var detail: String
        public var fix: String

        public init(id: String, title: String, status: Status, detail: String = "", fix: String = "") {
            self.id = id
            self.title = title
            self.status = status
            self.detail = detail
            self.fix = fix
        }
    }

    public var items: [Item]

    public init(items: [Item]) { self.items = items }

    public var failures: Int { items.filter { $0.status == .fail }.count }
    public var warnings: Int { items.filter { $0.status == .warn }.count }

    /// One line on the whole: what to do, or that nothing is.
    public var summary: String {
        switch (failures, warnings) {
        case (0, 0): return "Everything is in place."
        case (0, let w): return "\(w) to look at, nothing blocking."
        case (let f, 0): return "\(f) to fix."
        case (let f, let w): return "\(f) to fix, \(w) to look at."
        }
    }

    private struct Output: Decodable {
        var checks: [Item]
    }

    /// The doctor's output. When it couldn't run at all (no Python, a broken plugin), one failed item says why.
    public static func parse(_ r: CommandResult) -> SetupCheck {
        if let data = r.stdout.data(using: .utf8), let out = try? JSONDecoder().decode(Output.self, from: data) {
            return SetupCheck(items: out.checks)
        }
        let why = (r.stderr.isEmpty ? r.stdout : r.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
        return SetupCheck(items: [Item(id: "doctor", title: "Setup check", status: .fail,
            detail: why.isEmpty ? "kb doctor didn't answer (exit \(r.status))." : String(why.prefix(400)),
            fix: "MindWheel's command line needs Python 3. On a Mac, install Apple's command line tools with `xcode-select --install`.")])
    }

    /// Where `kb doctor --bundle --json` wrote the diagnostics file.
    public static func bundlePath(_ r: CommandResult) -> String? {
        guard r.status == 0, let data = r.stdout.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj["bundle"] as? String
    }
}

extension KBCLI {
    /// `kb doctor --json`; `deep` also loads the plugin in a real session. `claude` is the one the app uses.
    public func setupCheck(deep: Bool = false, claude: URL?) async -> SetupCheck {
        var cli = self
        if let claude { cli.environment["MINDWHEEL_CLAUDE"] = claude.path }
        return SetupCheck.parse(await cli.result(["doctor", "--json"] + (deep ? ["--deep"] : [])))
    }

    /// Writes the redacted diagnostics file into `folder` (the Desktop when nil) and returns its path.
    public func saveDiagnostics(in folder: URL? = nil, claude: URL?) async -> Result<String, KBCLIError> {
        var cli = self
        if let claude { cli.environment["MINDWHEEL_CLAUDE"] = claude.path }
        let args = ["doctor", "--json", "--bundle"] + (folder.map { [$0.path] } ?? [])
        let r = await cli.result(args)
        if let path = SetupCheck.bundlePath(r) { return .success(path) }
        return .failure(KBCLIError(arguments: args, status: r.status, stderr: r.stderr.isEmpty ? r.stdout : r.stderr))
    }
}

import Foundation

/// The Python 3 that comes inside MindWheel.app (`Contents/Resources/python`, put there by `macos/build.sh`), so a
/// new Mac needs no Python of its own. The user's Python is the fallback, and what the plugin uses outside the app.
public enum BundledPython {
    /// `python/bin/python3` in `resources`, when it is there and executable.
    public static func find(resources: URL?, isExecutable: (String) -> Bool = FileManager.default.isExecutableFile) -> URL? {
        guard let resources else { return nil }
        let url = resources.appendingPathComponent("python").appendingPathComponent("bin").appendingPathComponent("python3")
        return isExecutable(url.path) ? url : nil
    }

    /// A Python inside an app bundle's resources.
    public static func isBundled(_ url: URL) -> Bool { url.path.contains(".app/Contents/Resources/python/") }

    /// `resolved` with the bundled Python in place of the user's, when there is one.
    public static func preferring(_ bundled: URL?, in resolved: LoginShell.Resolved) -> LoginShell.Resolved {
        guard let bundled else { return resolved }
        return LoginShell.Resolved(environment: resolved.environment, claude: resolved.claude, python3: bundled, python3Arguments: [])
    }
}

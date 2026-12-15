import Foundation

/// Updating MindWheel in place: the checked DMG's app is copied beside the running one, checked again, and swapped in
/// by a small script once MindWheel has quit, which then opens the new one. If the swap fails, the old app goes back.
public enum AppUpdate {
    /// Why this copy can't replace itself, or nil when it can: it must sit in a folder it may write to, not on a
    /// disk image or in the read-only place macOS runs a downloaded app from (App Translocation).
    public static func cannotReplace(appPath: String, folderWritable: Bool) -> String? {
        if appPath.contains("/AppTranslocation/") || appPath.hasPrefix("/Volumes/") {
            return "MindWheel is running from the disk image or Downloads. Move it to Applications first, then it can update itself."
        }
        if !folderWritable {
            return "MindWheel can't write to the folder it's in, so it can't replace itself there."
        }
        return nil
    }

    /// The new app's problems, if any: it must be MindWheel (same bundle id) and the version that was offered.
    public static func problem(info: [String: Any], bundleID: String, version: String) -> String? {
        guard (info["CFBundleIdentifier"] as? String) == bundleID else {
            return "The downloaded app isn't MindWheel, so it wasn't installed."
        }
        guard (info["CFBundleShortVersionString"] as? String) == version else {
            return "The downloaded app is version \((info["CFBundleShortVersionString"] as? String) ?? "unknown"), not \(version), so it wasn't installed."
        }
        return nil
    }

    /// Beside the running app, on the same disk, so the swap is a rename.
    public static func stagedURL(for app: URL) -> URL {
        app.deletingLastPathComponent().appendingPathComponent(".\(app.deletingPathExtension().lastPathComponent)-update.app")
    }

    public static func backupURL(for app: URL) -> URL {
        app.deletingLastPathComponent().appendingPathComponent(".\(app.deletingPathExtension().lastPathComponent)-previous.app")
    }

    /// `sh -c script sh <pid> <current> <staged> <backup> <open command…>`: waits up to ten minutes for `pid` to end,
    /// swaps the apps (putting the old one back if the new one can't be moved in), then runs the open command.
    public static let swapScript = """
    pid=$1 current=$2 staged=$3 backup=$4; shift 4
    i=0
    while /bin/kill -0 "$pid" 2>/dev/null; do
      /bin/sleep 0.2; i=$((i+1))
      if [ $i -gt 3000 ]; then /bin/rm -rf "$staged"; exit 1; fi
    done
    /bin/rm -rf "$backup"
    if [ -d "$staged" ] && /bin/mv "$current" "$backup"; then
      if /bin/mv "$staged" "$current"; then /bin/rm -rf "$backup"; else /bin/mv "$backup" "$current"; fi
    fi
    /bin/rm -rf "$staged"
    exec "$@"
    """

    public static func swapArguments(pid: Int32, current: URL, open: [String]) -> [String] {
        ["-c", swapScript, "sh", String(pid), current.path, stagedURL(for: current).path, backupURL(for: current).path] + open
    }
}

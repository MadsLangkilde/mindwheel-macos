import Foundation

/// What MindWheel adds to the environment of the processes it starts (Claude sessions, test and build commands, `kb`),
/// which everything they start inherits in turn: the builds and tools sessions run stay out of the Dock, and the
/// daemons they leave behind don't hold gigabytes for hours after the work is done.
public enum ChildEnvironment {
    /// Java programs (a Compose or AWT test worker, a screenshot tool) start without a Dock icon. Each would otherwise
    /// get one that tries to come to the front, and keep it after exiting while a daemon started alongside it (Gradle,
    /// adb) still runs. Their windows still work.
    public static let javaOutOfDock = "-Dapple.awt.UIElement=true"
    /// Gradle daemons started here stop after this many idle minutes instead of Gradle's 180; the Kotlin daemon each
    /// one starts stops with it. One holds 1–4 GB, and sessions working side by side each start one.
    public static let gradleIdleMinutes = 10
    public static var gradleIdle: String { "-Dorg.gradle.daemon.idletimeout=\(gradleIdleMinutes * 60_000)" }

    /// `environment` with the additions. What the user set themselves stays as it is.
    public static func prepared(_ environment: [String: String], dock: Bool = hasDock) -> [String: String] {
        var env = environment
        if dock { env["JAVA_TOOL_OPTIONS"] = adding(javaOutOfDock, to: env["JAVA_TOOL_OPTIONS"], unlessSet: "apple.awt.UIElement") }
        env["GRADLE_OPTS"] = adding(gradleIdle, to: env["GRADLE_OPTS"], unlessSet: "org.gradle.daemon.idletimeout")
        return env
    }

    static func adding(_ option: String, to options: String?, unlessSet property: String) -> String {
        guard let options, !options.trimmingCharacters(in: .whitespaces).isEmpty else { return option }
        return options.contains(property) ? options : options + " " + option
    }

    public static var hasDock: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }
}

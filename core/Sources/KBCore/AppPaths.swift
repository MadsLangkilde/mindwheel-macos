import Foundation

/// MindWheel's own data (never the KB): crew state, scans, remote identity, histories.
/// macOS keeps the folder name from before the rename, `~/Library/Application Support/KB`; Windows uses
/// `%APPDATA%\MindWheel`, the place `kb` (scripts/kb.py) and the engine host's `engine.json` use too.
public enum AppPaths {
    public static var data: URL { data(environment: ProcessInfo.processInfo.environment) }

    public static func data(environment: [String: String]) -> URL {
        #if os(Windows)
        return dataFolder(windows: true, environment: environment, applicationSupport: applicationSupport)
        #else
        return dataFolder(windows: false, environment: environment, applicationSupport: applicationSupport)
        #endif
    }

    /// A file or folder in the data folder.
    public static func file(_ name: String) -> URL { data.appendingPathComponent(name) }

    /// The open instance's own data (sessions, factories, tests, scans): `MindWheelInstance.dataFolder(in:)`. Set once
    /// at launch, before anything reads it; nil is the data folder itself. The remote identity and paired phones stay
    /// in the data folder, shared by every instance.
    public nonisolated(unsafe) static var instanceFolder: URL?

    public static var instanceData: URL { instanceFolder ?? data }

    public static func instanceFile(_ name: String) -> URL { instanceData.appendingPathComponent(name) }

    static var applicationSupport: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    /// `MINDWHEEL_DATA` puts the data folder elsewhere: tests and a second engine next to the Mac app use it.
    static func dataFolder(windows: Bool, environment: [String: String], applicationSupport: URL) -> URL {
        if let custom = environment["MINDWHEEL_DATA"], !custom.isEmpty {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        if windows {
            if let appData = environment["APPDATA"], !appData.isEmpty {
                return URL(fileURLWithPath: appData, isDirectory: true).appendingPathComponent("MindWheel", isDirectory: true)
            }
            return applicationSupport.appendingPathComponent("MindWheel", isDirectory: true)
        }
        return applicationSupport.appendingPathComponent("KB", isDirectory: true)
    }
}

extension FileManager {
    /// Puts `newItem` in the place of `original`. Foundation on Windows doesn't implement `replaceItemAt` (it traps),
    /// so there the old file is removed and the new one moved in.
    public func replaceFile(at original: URL, with newItem: URL) throws {
        #if os(Windows)
        try removeItem(at: original)
        try moveItem(at: newItem, to: original)
        #else
        _ = try replaceItemAt(original, withItemAt: newItem)
        #endif
    }
}

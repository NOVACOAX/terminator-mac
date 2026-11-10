import Foundation

/// Locations of the files shared between the app, the `term` CLI and the helper.
public enum TerminatorPaths {
    /// Root state directory. `TERMINATOR_HOME` (read on every call) overrides the default
    /// `~/Library/Application Support/Terminator`.
    public static var home: URL {
        if let override = ProcessInfo.processInfo.environment["TERMINATOR_HOME"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appending(path: "Library/Application Support", directoryHint: .isDirectory)
        return support.appending(path: "Terminator", directoryHint: .isDirectory)
    }

    /// Stable home of the installed `term` and `terminator-awake` copies. Claude's settings point here, never
    /// into the `.app` bundle, so moving or deleting the app cannot break Claude's Bash tool.
    public static var binDir: URL { home.appending(path: "bin", directoryHint: .isDirectory) }

    public static var runs: URL { home.appending(path: "runs", directoryHint: .isDirectory) }
    public static var sleep: URL { home.appending(path: "sleep", directoryHint: .isDirectory) }
    public static var settingsFile: URL { home.appending(path: "settings.json", directoryHint: .notDirectory) }
}

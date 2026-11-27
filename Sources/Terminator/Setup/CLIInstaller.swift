import Foundation
import TerminatorKit

/// The app side of installing `term` and `terminator-awake`: stable copies in
/// `~/Library/Application Support/Terminator/bin` (what Claude's settings point at, so moving or deleting the
/// app never breaks Claude) plus convenience links in `~/.local/bin` for Terminal. The file work lives in
/// `BinaryInstaller`. Shell profiles are never edited: `pathHint` is shown for the user to copy.
enum CLIInstaller {
    static var installer: BinaryInstaller {
        BinaryInstaller(
            helpersDir: Bundle.main.bundleURL.appending(path: "Contents/Helpers", directoryHint: .isDirectory),
            stableDir: ClaudeIntegration.defaultBinDir,
            userBinDir: URL(fileURLWithPath: NSHomeDirectory()).appending(path: ".local/bin", directoryHint: .isDirectory))
    }

    /// The helpers exist in this bundle (dev builds may not have them).
    static var isAvailable: Bool { installer.bundleHasHelpers }

    static let pathHint = #"export PATH="$HOME/.local/bin:$PATH""#

    struct Status: Equatable {
        /// The stable copies exist and run: enough for Claude Code.
        var installed: Bool
        /// The `~/.local/bin` links point at the copies: what Terminal needs.
        var linked: Bool
        var binDirOnPath: Bool
        var complete: Bool { installed && linked }
    }

    /// - Parameter path: the PATH to test against; defaults to this process's, which for an app
    ///   launched from Finder is not the user's shell PATH (see `loginShellPath`).
    static func status(path: String? = nil) -> Status {
        let installer = installer
        let entries = (path ?? ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let wanted = [installer.userBinDir.path, "$HOME/.local/bin", "~/.local/bin"]
        return Status(
            installed: installer.copiesInstalled, linked: installer.linked,
            binDirOnPath: entries.contains { wanted.contains($0) })
    }

    static func install() throws {
        let installer = installer
        try installer.installCopies()
        try installer.link()
    }

    /// Rewrites the stable copies from this bundle (used when Claude's settings point at copies that are gone).
    static func repair() throws {
        try installer.installCopies()
    }

    /// App launch: an updated app refreshes copies the user installed earlier; never installs by itself.
    static func refreshAtLaunch() {
        installer.refreshIfStale()
    }

    /// Removes the `~/.local/bin` links. The copies are deleted too unless Claude's settings still use them,
    /// in which case deleting them would break Claude's Bash tool or hooks.
    static func uninstall(claude: ClaudeIntegration = ClaudeIntegration()) {
        let installer = installer
        installer.unlink()
        let status = claude.status()
        if status.termPrefix != .on && status.keepAwake != .on && status.problem == nil {
            installer.removeCopies()
        }
    }

    /// The PATH a new terminal would have, read from the user's login shell (profiles are only read).
    /// Nil if the shell does not answer within two seconds.
    static func loginShellPath() async -> String? {
        await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
            process.arguments = ["-l", "-i", "-c", "printf '<<%s>>' \"$PATH\""]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return nil }
            let killer = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 2, execute: killer)
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            killer.cancel()
            let text = String(decoding: data, as: UTF8.self)
            guard let open = text.range(of: "<<", options: .backwards),
                  let close = text.range(of: ">>", range: open.upperBound..<text.endIndex) else { return nil }
            return String(text[open.upperBound..<close.lowerBound])
        }.value
    }
}

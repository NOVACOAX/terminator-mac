import Foundation
import TerminatorKit

/// Links the `term` and `terminator-awake` helpers from the app bundle into `~/.local/bin`.
/// Shell profiles are never edited: `pathHint` is shown for the user to copy.
enum CLIInstaller {
    static let tools = ["term", "terminator-awake"]

    enum InstallError: Error, CustomStringConvertible {
        case notAvailable
        case blocked(String)

        var description: String {
            switch self {
            case .notAvailable: "The command-line tools are not available in this build of Terminator."
            case .blocked(let path): "\(path) already exists and is not a link made by Terminator, so it was left alone."
            }
        }
    }

    static var binDir: URL { ClaudeIntegration.defaultBinDir }
    static var helpersDir: URL { Bundle.main.bundleURL.appending(path: "Contents/Helpers", directoryHint: .isDirectory) }

    /// The helpers exist in this bundle (dev builds may not have them).
    static var isAvailable: Bool {
        tools.allSatisfy { FileManager.default.isExecutableFile(atPath: helpersDir.appending(path: $0).path) }
    }

    static let pathHint = #"export PATH="$HOME/.local/bin:$PATH""#

    /// - Parameter path: the PATH to test against; defaults to this process's, which for an app
    ///   launched from Finder is not the user's shell PATH (see `loginShellPath`).
    static func status(path: String? = nil) -> (linked: Bool, binDirOnPath: Bool) {
        let fm = FileManager.default
        let linked = tools.allSatisfy { tool in
            let link = binDir.appending(path: tool).path
            guard let dest = try? fm.destinationOfSymbolicLink(atPath: link) else { return false }
            return fm.isExecutableFile(atPath: dest) && dest == helpersDir.appending(path: tool).path
        }
        let entries = (path ?? ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let wanted = [binDir.path, "$HOME/.local/bin", "~/.local/bin"]
        return (linked, entries.contains { wanted.contains($0) })
    }

    static func install() throws {
        guard isAvailable else { throw InstallError.notAvailable }
        let fm = FileManager.default
        try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
        for tool in tools {
            let link = binDir.appending(path: tool)
            let target = helpersDir.appending(path: tool).path
            if let existing = try? fm.destinationOfSymbolicLink(atPath: link.path) {
                if existing == target { continue }
                // A link from another copy of Terminator (the app moved): replace it.
                guard existing.hasSuffix("/Contents/Helpers/\(tool)") else { throw InstallError.blocked(link.path) }
                try fm.removeItem(at: link)
            } else if fm.fileExists(atPath: link.path) {
                throw InstallError.blocked(link.path)
            }
            try fm.createSymbolicLink(atPath: link.path, withDestinationPath: target)
        }
    }

    /// Removes only links that point into a Terminator bundle.
    static func uninstall() {
        let fm = FileManager.default
        for tool in tools {
            let link = binDir.appending(path: tool).path
            if let dest = try? fm.destinationOfSymbolicLink(atPath: link), dest.hasSuffix("/Contents/Helpers/\(tool)") {
                try? fm.removeItem(atPath: link)
            }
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

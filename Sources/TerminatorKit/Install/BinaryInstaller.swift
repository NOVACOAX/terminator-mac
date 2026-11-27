import Foundation

/// Keeps COPIES of `term` and `terminator-awake` in a stable directory outside the app bundle
/// (`TerminatorPaths.binDir`), so Claude's settings never depend on where the `.app` lives. Optional
/// symlinks in the user's own bin directory (for example `~/.local/bin`) point at those copies.
public struct BinaryInstaller: Sendable {
    public static let tools = ["term", "terminator-awake"]
    /// `term-claude` → `term` in `stableDir`: the flag-less Claude prefix (see `term`'s entry point).
    public static let prefixAlias = "term-claude"

    public enum InstallError: Error, Equatable, CustomStringConvertible, Sendable {
        case notAvailable
        case blocked(String)

        public var description: String {
            switch self {
            case .notAvailable: "The command-line tools are not available in this build of Terminator."
            case .blocked(let path): "\(path) already exists and is not a link made by Terminator, so it was left alone."
            }
        }
    }

    /// `Contents/Helpers` of the running app: where the bundled binaries are.
    public let helpersDir: URL
    /// The stable directory holding the copies.
    public let stableDir: URL
    /// Where the optional convenience symlinks go (`~/.local/bin`).
    public let userBinDir: URL

    public init(helpersDir: URL, stableDir: URL, userBinDir: URL) {
        self.helpersDir = helpersDir
        self.stableDir = stableDir
        self.userBinDir = userBinDir
    }

    private func fm() -> FileManager { FileManager.default }

    /// The bundle contains runnable helpers (dev builds may not).
    public var bundleHasHelpers: Bool {
        Self.tools.allSatisfy { fm().isExecutableFile(atPath: helpersDir.appending(path: $0).path) }
    }

    /// Every copy (and the `term-claude` link) exists and is executable.
    public var copiesInstalled: Bool {
        (Self.tools + [Self.prefixAlias]).allSatisfy { fm().isExecutableFile(atPath: stableDir.appending(path: $0).path) }
    }

    /// At least one copy exists (the user installed before), so launch-time refresh applies.
    public var anyCopyPresent: Bool {
        Self.tools.contains { fm().fileExists(atPath: stableDir.appending(path: $0).path) }
    }

    /// Every copy is byte-identical to the bundled helper.
    public var copiesCurrent: Bool {
        Self.tools.allSatisfy {
            fm().contentsEqual(atPath: helpersDir.appending(path: $0).path, andPath: stableDir.appending(path: $0).path)
        }
    }

    /// Every convenience link exists and resolves to the stable copy.
    public var linked: Bool {
        copiesInstalled && Self.tools.allSatisfy { tool in
            guard let dest = try? fm().destinationOfSymbolicLink(atPath: userBinDir.appending(path: tool).path) else { return false }
            return dest == stableDir.appending(path: tool).path
        }
    }

    // MARK: - Copies

    /// Copies (or refreshes) both binaries into `stableDir`: written next to the target and renamed into
    /// place, so a running `term` is never overwritten in place; mode 0755; quarantine flag removed.
    public func installCopies() throws {
        guard bundleHasHelpers else { throw InstallError.notAvailable }
        try fm().createDirectory(at: stableDir, withIntermediateDirectories: true)
        for tool in Self.tools {
            let source = helpersDir.appending(path: tool)
            let destination = stableDir.appending(path: tool)
            if fm().fileExists(atPath: destination.path), fm().contentsEqual(atPath: source.path, andPath: destination.path) {
                Self.prepare(destination)
                continue
            }
            let temporary = stableDir.appending(path: ".\(tool).\(UUID().uuidString).tmp")
            try fm().copyItem(at: source, to: temporary)
            Self.prepare(temporary)
            if fm().fileExists(atPath: destination.path) {
                _ = try fm().replaceItemAt(destination, withItemAt: temporary)
            } else {
                try fm().moveItem(at: temporary, to: destination)
            }
        }
        // Relative, so it keeps pointing at the copy next to it.
        let alias = stableDir.appending(path: Self.prefixAlias)
        if (try? fm().destinationOfSymbolicLink(atPath: alias.path)) != "term" {
            try? fm().removeItem(at: alias)
            try fm().createSymbolicLink(atPath: alias.path, withDestinationPath: "term")
        }
    }

    /// App launch: when copies exist but differ from the bundled helpers (an update), or the `term-claude` link
    /// is missing (an install from before it existed), refresh them. Returns true if anything was rewritten.
    /// Never creates copies the user did not ask for.
    @discardableResult
    public func refreshIfStale() -> Bool {
        guard bundleHasHelpers, anyCopyPresent, !copiesCurrent || !copiesInstalled else { return false }
        return (try? installCopies()) != nil
    }

    private static func prepare(_ url: URL) {
        chmod(url.path, 0o755)
        removexattr(url.path, "com.apple.quarantine", 0)
    }

    // MARK: - Links

    /// Links `<userBinDir>/<tool>` to the stable copies. Replaces links Terminator made earlier (into an app
    /// bundle or the stable dir); refuses to touch anything else.
    public func link() throws {
        guard copiesInstalled else { throw InstallError.notAvailable }
        try fm().createDirectory(at: userBinDir, withIntermediateDirectories: true)
        for tool in Self.tools {
            let link = userBinDir.appending(path: tool)
            let target = stableDir.appending(path: tool).path
            if let existing = try? fm().destinationOfSymbolicLink(atPath: link.path) {
                if existing == target { continue }
                guard isOurs(linkDestination: existing, tool: tool) else { throw InstallError.blocked(link.path) }
                try fm().removeItem(at: link)
            } else if fm().fileExists(atPath: link.path) {
                throw InstallError.blocked(link.path)
            }
            try fm().createSymbolicLink(atPath: link.path, withDestinationPath: target)
        }
    }

    /// Removes the convenience links (only ones that point at Terminator's copies or a Terminator bundle).
    public func unlink() {
        for tool in Self.tools {
            let link = userBinDir.appending(path: tool).path
            if let dest = try? fm().destinationOfSymbolicLink(atPath: link), isOurs(linkDestination: dest, tool: tool) {
                try? fm().removeItem(atPath: link)
            }
        }
    }

    /// Deletes the stable copies. The caller must make sure no Claude setting still points at them.
    public func removeCopies() {
        for tool in Self.tools + [Self.prefixAlias] { try? fm().removeItem(at: stableDir.appending(path: tool)) }
    }

    private func isOurs(linkDestination dest: String, tool: String) -> Bool {
        dest == stableDir.appending(path: tool).path || dest.hasSuffix("/Contents/Helpers/\(tool)")
    }
}

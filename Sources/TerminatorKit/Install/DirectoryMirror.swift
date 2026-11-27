import Foundation

/// Keeps `target` an exact copy of `source` (a folder): replaced as a whole, via a sibling temporary copy,
/// when missing or different. Used for the Chrome extension, which browsers load from a normal folder
/// because Finder and Chrome's folder picker cannot open one inside an app bundle.
public enum DirectoryMirror {
    /// Returns true when it copied anything.
    @discardableResult
    public static func sync(from source: URL, to target: URL) throws -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: target.path), fm.contentsEqual(atPath: source.path, andPath: target.path) { return false }
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = target.deletingLastPathComponent()
            .appending(path: ".\(target.lastPathComponent)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.copyItem(at: source, to: temporary)
        do {
            if fm.fileExists(atPath: target.path) {
                _ = try fm.replaceItemAt(target, withItemAt: temporary)
            } else {
                try fm.moveItem(at: temporary, to: target)
            }
        } catch {
            try? fm.removeItem(at: temporary)
            throw error
        }
        return true
    }
}

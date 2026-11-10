import Foundation

public enum RunStoreError: Error, Sendable, Equatable {
    case invalidID(String)
}

/// File-backed store of run records. Layout: `root/<id>/meta.json` and `root/<id>/output.log`.
/// Directories are created 0700 and files 0600 (run output can contain secrets).
public struct RunStore: Sendable {
    public static let defaultSizeCap: UInt64 = 200 * 1024 * 1024

    static let endedGrace: TimeInterval = 5
    static let maxAge: TimeInterval = 24 * 3600

    public let root: URL
    public let sizeCap: UInt64

    public init(root: URL = TerminatorPaths.runs) {
        self.init(root: root, sizeCap: Self.defaultSizeCap)
    }

    public init(root: URL, sizeCap: UInt64) {
        self.root = root
        self.sizeCap = sizeCap
    }

    // MARK: - CRUD

    /// Creates the run directory and writes `meta.json`. Returns the URL of `output.log`.
    @discardableResult
    public func create(_ r: RunRecord) throws -> URL {
        guard Self.isValidID(r.id) else { throw RunStoreError.invalidID(r.id) }
        let fm = FileManager.default
        let private700: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: private700)
        try fm.createDirectory(at: dir(r.id), withIntermediateDirectories: true, attributes: private700)
        try write(r)
        return outputURL(id: r.id)
    }

    public func update(_ r: RunRecord) throws {
        guard Self.isValidID(r.id) else { throw RunStoreError.invalidID(r.id) }
        try write(r)
    }

    /// All readable records, oldest first. Unreadable or corrupt entries are skipped.
    public func list() -> [RunRecord] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil) else { return [] }
        return entries.compactMap { read(dir: $0) }
            .sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
    }

    public func outputURL(id: String) -> URL {
        dir(id).appending(path: "output.log", directoryHint: .notDirectory)
    }

    public func remove(id: String) {
        guard Self.isValidID(id) else { return }
        try? FileManager.default.removeItem(at: dir(id))
    }

    // MARK: - Pruning

    /// Removes runs that ended more than 5 s ago, runs whose `termPid` is dead with no `endedAt`,
    /// and anything older than 24 h; then deletes the oldest runs until `root` fits in `sizeCap`.
    public func prune(now: Date, isAlive: (Int32) -> Bool) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey]) else { return }

        var survivors: [(url: URL, started: Date)] = []
        for url in entries {
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            guard let r = read(dir: url) else {
                // Unreadable metadata: only reclaim it once it is clearly stale.
                let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate) ?? now
                if now.timeIntervalSince(modified) > Self.maxAge {
                    try? fm.removeItem(at: url)
                } else {
                    survivors.append((url, modified))
                }
                continue
            }
            let endedLongAgo = r.endedAt.map { now.timeIntervalSince($0) > Self.endedGrace } ?? false
            let orphaned = r.endedAt == nil && !isAlive(r.termPid)
            let tooOld = now.timeIntervalSince(r.startedAt) > Self.maxAge
            if endedLongAgo || orphaned || tooOld {
                try? fm.removeItem(at: url)
            } else {
                survivors.append((url, r.startedAt))
            }
        }

        survivors.sort { $0.started < $1.started }
        var sizes = survivors.map { Self.directorySize($0.url) }
        var total = sizes.reduce(0, +)
        var index = 0
        while total > sizeCap, index < survivors.count {
            try? fm.removeItem(at: survivors[index].url)
            total -= min(total, sizes[index])
            sizes[index] = 0
            index += 1
        }
    }

    // MARK: - Helpers

    private func dir(_ id: String) -> URL {
        root.appending(path: id, directoryHint: .isDirectory)
    }

    private func metaURL(in dir: URL) -> URL {
        dir.appending(path: "meta.json", directoryHint: .notDirectory)
    }

    private func write(_ r: RunRecord) throws {
        let data = try JSONEncoder().encode(r)
        let url = metaURL(in: dir(r.id))
        try data.write(to: url, options: .atomic)
        // Run output can contain secrets: owner-only, like the log.
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func read(dir: URL) -> RunRecord? {
        guard let data = try? Data(contentsOf: metaURL(in: dir)) else { return nil }
        return try? JSONDecoder().decode(RunRecord.self, from: data)
    }

    private static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id != "." && id != ".." && !id.contains("/") && !id.contains("\0")
    }

    private static func directorySize(_ url: URL) -> UInt64 {
        guard let walker = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey]) else { return 0 }
        var total: UInt64 = 0
        for case let file as URL in walker {
            let values = try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
            total += UInt64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
        }
        return total
    }
}

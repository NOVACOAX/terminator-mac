import Darwin
import Foundation

/// Per-Claude-session keep-awake state, one JSON file per session under `TerminatorPaths.sleep`.
public struct SleepSessionState: Codable, Sendable, Equatable {
    public var sessionId: String
    public var cwd: String
    /// The Claude process this session lives in; 0 when it could not be found.
    public var claudePid: Int32
    public var keeperPid: Int32?
    public var caffeinatePid: Int32?
    public var startedAt: Date
    public var lastActivity: Date
    public var turnActive: Bool
    /// `desktop`, `vscode` or `cli` when known.
    public var origin: String?

    public init(
        sessionId: String, cwd: String, claudePid: Int32, keeperPid: Int32? = nil,
        caffeinatePid: Int32? = nil, startedAt: Date, lastActivity: Date, turnActive: Bool,
        origin: String? = nil
    ) {
        self.sessionId = sessionId
        self.cwd = cwd
        self.claudePid = claudePid
        self.keeperPid = keeperPid
        self.caffeinatePid = caffeinatePid
        self.startedAt = startedAt
        self.lastActivity = lastActivity
        self.turnActive = turnActive
        self.origin = origin
    }
}

public enum SleepStateError: Error, Sendable, Equatable {
    case invalidID(String)
    case lockFailed(Int32)
}

/// File-backed store. Readers never block (files are replaced atomically); writers serialise on a
/// `flock` of `<root>/.lock`.
public struct SleepStateStore: Sendable {
    public let root: URL

    public init(root: URL = TerminatorPaths.sleep) {
        self.root = root
    }

    public func read(_ id: String) -> SleepSessionState? {
        guard Self.isValidID(id), let data = try? Data(contentsOf: fileURL(id)) else { return nil }
        return try? JSONDecoder().decode(SleepSessionState.self, from: data)
    }

    /// Every readable state, oldest session first.
    public func all() -> [SleepSessionState] {
        guard let entries = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        else { return [] }
        return entries
            .filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasPrefix(".") }
            .compactMap { try? Data(contentsOf: $0) }
            .compactMap { try? JSONDecoder().decode(SleepSessionState.self, from: $0) }
            .sorted { ($0.startedAt, $0.sessionId) < ($1.startedAt, $1.sessionId) }
    }

    /// Locked read-modify-write. Setting the state to `nil` deletes the file.
    public func mutate(_ id: String, _ f: (inout SleepSessionState?) -> Void) throws {
        guard Self.isValidID(id) else { throw SleepStateError.invalidID(id) }
        try withLock {
            var state: SleepSessionState? = read(id)
            let before = state
            f(&state)
            if state == before { return }
            if let state {
                try JSONEncoder().encode(state).write(to: fileURL(id), options: .atomic)
            } else {
                try? FileManager.default.removeItem(at: fileURL(id))
            }
        }
    }

    public func remove(_ id: String) {
        guard Self.isValidID(id) else { return }
        if (try? withLock({ try? FileManager.default.removeItem(at: fileURL(id)) })) == nil {
            try? FileManager.default.removeItem(at: fileURL(id))
        }
    }

    // MARK: - Internals

    private func fileURL(_ id: String) -> URL {
        root.appending(path: "\(id).json", directoryHint: .notDirectory)
    }

    private func withLock<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let path = root.appending(path: ".lock", directoryHint: .notDirectory).path
        // O_CLOEXEC: a keeper spawned while we hold the lock must not inherit it.
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw SleepStateError.lockFailed(errno) }
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            if errno != EINTR { throw SleepStateError.lockFailed(errno) }
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }

    private static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && !id.hasPrefix(".") && !id.contains("/") && !id.contains("\0")
    }
}

public enum AwakeDecision {
    /// Keep the Mac awake while Claude is alive and either a turn is active (and not idle for too
    /// long) or a finite `term` run still belongs to the session.
    public static func stayAwake(
        state: SleepSessionState, now: Date, idleLimit: TimeInterval, claudeAlive: Bool, liveFiniteRuns: Int
    ) -> Bool {
        claudeAlive && ((state.turnActive && now.timeIntervalSince(state.lastActivity) < idleLimit) || liveFiniteRuns > 0)
    }
}

/// Which `term` runs may keep the Mac awake on behalf of a session.
public enum AwakeRuns {
    /// A single run older than this no longer keeps the Mac awake (a forgotten or wedged command must not
    /// hold the machine up forever).
    public static let maxRunAge: TimeInterval = 4 * 3600

    /// Live runs of `sessionId` that count as "work": still running, younger than `maxRunAge`, and not
    /// `.other` (hooks and MCP stdio servers, which are meant to live as long as Claude does).
    public static func candidates(
        in runs: [RunRecord], sessionId: String, now: Date, isRunning: (Int32) -> Bool
    ) -> [RunRecord] {
        runs.filter {
            $0.sessionId == sessionId && $0.endedAt == nil && $0.kind != .other
                && now.timeIntervalSince($0.startedAt) < maxRunAge && isRunning($0.termPid)
        }
    }
}

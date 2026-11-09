import Foundation

public enum RunSource: String, Codable, Sendable {
    case claude, user
}

/// Set only by `term --claude-prefix`. `nil` means unknown and is treated as a normal run.
public enum RunKind: String, Codable, Sendable {
    case bashTool, other
}

/// One command run under `term`, persisted as `<runs>/<id>/meta.json`.
public struct RunRecord: Codable, Identifiable, Sendable, Equatable {
    public var id: String
    public var command: [String]
    public var cwd: String
    public var termPid: Int32
    public var childPid: Int32?
    public var startedAt: Date
    public var endedAt: Date?
    public var exitCode: Int32?
    public var source: RunSource
    public var sessionId: String?
    public var claudePid: Int32?
    public var truncated: Bool
    public var kind: RunKind?

    public init(
        id: String, command: [String], cwd: String, termPid: Int32, childPid: Int32? = nil,
        startedAt: Date, endedAt: Date? = nil, exitCode: Int32? = nil, source: RunSource,
        sessionId: String? = nil, claudePid: Int32? = nil, truncated: Bool = false,
        kind: RunKind? = nil
    ) {
        self.id = id
        self.command = command
        self.cwd = cwd
        self.termPid = termPid
        self.childPid = childPid
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.exitCode = exitCode
        self.source = source
        self.sessionId = sessionId
        self.claudePid = claudePid
        self.truncated = truncated
        self.kind = kind
    }
}

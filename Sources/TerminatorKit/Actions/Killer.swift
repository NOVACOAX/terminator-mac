import Darwin
import Foundation

/// A process identified by pid *and* start time, so a recycled pid is never signalled by mistake.
public struct ProcessTarget: Sendable, Hashable {
    public let pid: Int32
    public let startTime: Date

    public init(pid: Int32, startTime: Date) {
        self.pid = pid
        self.startTime = startTime
    }
}

public enum KillPermission: Equatable, Sendable {
    case allowed
    case protected(reason: String)
}

public enum KillResult: Equatable, Sendable {
    case sent, gone, refusedStale
    case failed(errno: Int32)
}

/// Signals processes, refusing anything that is protected or no longer the process the user saw.
public enum Killer {
    private static let protectedNames: Set<String> = ["WindowServer", "kernel_task", "loginwindow", "launchd"]

    public static func permission(
        for s: ProcessSnapshot, selfPid: Int32 = getpid(), currentUid: uid_t = getuid(),
        protectedPids: Set<Int32> = []
    ) -> KillPermission {
        if s.pid == selfPid { return .protected(reason: "This is Terminator itself") }
        if s.pid == 0 || s.pid == 1 { return .protected(reason: "Core part of macOS") }
        if s.uid != currentUid { return .protected(reason: "Owned by the system") }
        if protectedNames.contains(s.name) { return .protected(reason: "Core part of macOS") }
        if protectedPids.contains(s.pid) { return .protected(reason: "Runs the session that is running Terminator") }
        return .allowed
    }

    /// Asks the process to quit (SIGTERM).
    public static func terminate(_ t: ProcessTarget) -> KillResult { send(SIGTERM, to: t) }

    /// Kills the process outright (SIGKILL).
    public static func forceKill(_ t: ProcessTarget) -> KillResult { send(SIGKILL, to: t) }

    /// Roles whose loss would take down a lot of the user's work, so the UI should ask first.
    public static func needsConfirmation(_ role: ProcessRole) -> Bool {
        switch role {
        case .vscodeMain, .vscodeExtensionHost, .vscodePtyHost, .claudeDesktopMain, .claudeCodeSession,
            .chromeBrowser:
            true
        default:
            false
        }
    }

    private static func send(_ signal: Int32, to t: ProcessTarget) -> KillResult {
        // Never signal pid 0 (our process group), negative pids (groups) or launchd.
        guard t.pid > 1 else { return .failed(errno: EPERM) }
        guard ProcessInspector.isAlive(pid: t.pid, startTime: t.startTime) else { return .refusedStale }
        if kill(t.pid, signal) == 0 { return .sent }
        let code = errno
        return code == ESRCH ? .gone : .failed(errno: code)
    }
}

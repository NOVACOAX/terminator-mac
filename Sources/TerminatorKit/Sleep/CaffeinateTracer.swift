import Foundation

/// Why a `caffeinate` process exists.
public enum CaffeinateOrigin: Sendable {
    case claudeSession(SleepSessionState, sessionAlive: Bool, idleFor: TimeInterval)
    case parent(ProcessSnapshot)
    case orphaned
}

public enum CaffeinateTracer {
    /// A state whose `caffeinatePid` matches wins. Otherwise a live parent other than launchd is
    /// the origin; anything else is orphaned.
    public static func origin(
        caffeinate: ProcessSnapshot, states: [SleepSessionState], now: Date
    ) -> CaffeinateOrigin {
        if let state = states.first(where: { $0.caffeinatePid == caffeinate.pid }) {
            let alive = state.claudePid <= 0 || ProcessTree.isRunning(pid: state.claudePid)
            return .claudeSession(state, sessionAlive: alive, idleFor: max(0, now.timeIntervalSince(state.lastActivity)))
        }
        if caffeinate.ppid > 1, ProcessTree.isRunning(pid: caffeinate.ppid),
           let parent = ProcessInspector.snapshot(pid: caffeinate.ppid) {
            return .parent(parent)
        }
        return .orphaned
    }
}

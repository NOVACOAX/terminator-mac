import Foundation
import Testing
@testable import TerminatorKit

private func state(
    _ id: String = "s1", claudePid: Int32 = getpid(), caffeinatePid: Int32? = nil,
    lastActivity: Date, turnActive: Bool = true
) -> SleepSessionState {
    SleepSessionState(
        sessionId: id, cwd: "/tmp", claudePid: claudePid, caffeinatePid: caffeinatePid,
        startedAt: lastActivity, lastActivity: lastActivity, turnActive: turnActive)
}

@Suite struct SleepSessionTests {
    @Test func decisionTable() {
        let now = Date()
        let limit: TimeInterval = 15 * 60
        func stay(_ s: SleepSessionState, alive: Bool = true, runs: Int = 0) -> Bool {
            AwakeDecision.stayAwake(state: s, now: now, idleLimit: limit, claudeAlive: alive, liveFiniteRuns: runs)
        }
        #expect(stay(state(lastActivity: now - 14 * 60)))
        #expect(!stay(state(lastActivity: now - 16 * 60)))
        #expect(stay(state(lastActivity: now - 60 * 60, turnActive: false), runs: 1))
        #expect(!stay(state(lastActivity: now, turnActive: false)))
        #expect(!stay(state(lastActivity: now), alive: false, runs: 1))
    }

    @Test func awakeRunsIgnoreOtherKindAndOldRuns() {
        let now = Date()
        func run(_ id: String, kind: RunKind?, age: TimeInterval, ended: Bool = false, session: String = "s1") -> RunRecord {
            RunRecord(
                id: id, command: ["x"], cwd: "/", termPid: 10, startedAt: now - age,
                endedAt: ended ? now : nil, source: .claude, sessionId: session, kind: kind)
        }
        let all = [
            run("bash", kind: .bashTool, age: 60), run("unknown", kind: nil, age: 60),
            run("mcp", kind: .other, age: 60), run("old", kind: .bashTool, age: AwakeRuns.maxRunAge + 1),
            run("ended", kind: .bashTool, age: 60, ended: true), run("foreign", kind: .bashTool, age: 60, session: "s2"),
        ]
        let ids = AwakeRuns.candidates(in: all, sessionId: "s1", now: now, isRunning: { _ in true }).map(\.id)
        #expect(ids == ["bash", "unknown"])
        #expect(AwakeRuns.candidates(in: all, sessionId: "s1", now: now, isRunning: { _ in false }).isEmpty)
        #expect(AwakeRuns.maxRunAge == 4 * 3600)
    }

    @Test func tracerMatchesStateByCaffeinatePid() {
        let now = Date()
        let s = state(caffeinatePid: 4242, lastActivity: now - 100)
        let snap = ProcessSnapshot(
            pid: 4242, ppid: 1, uid: 501, name: "caffeinate", executablePath: "/usr/bin/caffeinate",
            arguments: [], cwd: nil, startTime: now, physFootprint: 0, cpuTimeNs: 0)
        guard case .claudeSession(let found, let alive, let idle) = CaffeinateTracer.origin(
            caffeinate: snap, states: [state("other", lastActivity: now), s], now: now) else {
            Issue.record("expected claudeSession")
            return
        }
        #expect(found.sessionId == "s1")
        #expect(alive)
        #expect(abs(idle - 100) < 1)
    }

    @Test func tracerOrphanWhenParentIsLaunchd() {
        let snap = ProcessSnapshot(
            pid: 4243, ppid: 1, uid: 501, name: "caffeinate", executablePath: nil,
            arguments: [], cwd: nil, startTime: .now, physFootprint: 0, cpuTimeNs: 0)
        guard case .orphaned = CaffeinateTracer.origin(caffeinate: snap, states: [], now: .now) else {
            Issue.record("expected orphaned")
            return
        }
    }

    @Test func tracerReportsLiveParent() {
        let snap = ProcessSnapshot(
            pid: 4244, ppid: getpid(), uid: 501, name: "caffeinate", executablePath: nil,
            arguments: [], cwd: nil, startTime: .now, physFootprint: 0, cpuTimeNs: 0)
        guard case .parent(let p) = CaffeinateTracer.origin(caffeinate: snap, states: [], now: .now) else {
            Issue.record("expected parent")
            return
        }
        #expect(p.pid == getpid())
    }

    @Test func storeMutateReadRemove() throws {
        try withTempDir { dir in
            let store = SleepStateStore(root: dir.appending(path: "sleep"))
            try store.mutate("a") { $0 = state("a", lastActivity: .now) }
            #expect(store.read("a")?.sessionId == "a")
            try store.mutate("a") { $0?.turnActive = false }
            #expect(store.read("a")?.turnActive == false)
            #expect(store.all().count == 1)
            try store.mutate("b") { _ in }  // closure leaves nil: nothing is created
            #expect(store.read("b") == nil)
            store.remove("a")
            #expect(store.all().isEmpty)
            #expect(throws: SleepStateError.self) { try store.mutate("../x") { _ in } }
        }
    }
}

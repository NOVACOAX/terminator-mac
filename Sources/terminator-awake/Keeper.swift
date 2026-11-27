import Darwin
import Dispatch
import Foundation
import TerminatorKit

/// One keeper per Claude session. Owns a `caffeinate -dimsu -w <keeper pid>` and decides, every
/// interval, whether the session still deserves it.
final class Keeper: @unchecked Sendable {
    private let id: String
    private let store = SleepStateStore()
    private let runs = RunStore()
    private let me = getpid()
    private var caffeinate: Process?
    private var timer: DispatchSourceTimer?
    private var signals: [DispatchSourceSignal] = []

    init(sessionId: String) {
        id = sessionId
    }

    func run() -> Never {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [self] in finish() }
            source.resume()
            signals.append(source)
        }

        // Read under the lock so we wait for the spawning hook to record our pid.
        var mine = false
        do {
            try store.mutate(id) { state in
                guard state?.keeperPid == me else { return }
                mine = true
                if let pid = startCaffeinate() { state?.caffeinatePid = pid }
            }
        } catch {
            exit(0)
        }
        guard mine, caffeinate != nil else {
            stopCaffeinate()
            exit(0)
        }

        let timer = DispatchSource.makeTimerSource(queue: .main)
        let interval = AwakeEnv.keeperInterval
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [self] in tick() }
        timer.resume()
        self.timer = timer
        dispatchMain()
    }

    private func startCaffeinate() -> Int32? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        p.arguments = ["-dimsu", "-w", String(me)]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        caffeinate = p
        return p.processIdentifier
    }

    private func stopCaffeinate() {
        if let caffeinate, caffeinate.isRunning {
            caffeinate.terminate()
            caffeinate.waitUntilExit()
        }
    }

    /// Kill caffeinate, drop our state (only if it is still ours), exit.
    private func finish() -> Never {
        stopCaffeinate()
        try? store.mutate(id) { state in
            if state?.keeperPid == me { state = nil }
        }
        exit(0)
    }

    private func tick() {
        guard let current = store.read(id), current.keeperPid == me else {
            stopCaffeinate()  // ended or superseded: the state is not ours to touch
            exit(0)
        }
        guard caffeinate?.isRunning == true else { finish() }  // someone turned it off: leave it off

        let idleLimit = TerminatorSettings.load().idleMinutes * 60
        let claudeAlive = current.claudePid <= 0 || ProcessTree.isRunning(pid: current.claudePid)
        let finite = liveFiniteRuns()
        let now = Date()

        var stop = false
        do {
            // Decide on the freshest state, under the lock, so a prompt racing us wins.
            try store.mutate(id) { state in
                guard let s = state, s.keeperPid == me else { stop = true; return }
                if !AwakeDecision.stayAwake(
                    state: s, now: now, idleLimit: idleLimit, claudeAlive: claudeAlive, liveFiniteRuns: finite) {
                    state = nil
                    stop = true
                }
            }
        } catch {
            stop = !AwakeDecision.stayAwake(
                state: current, now: now, idleLimit: idleLimit, claudeAlive: claudeAlive, liveFiniteRuns: finite)
        }
        if stop {
            stopCaffeinate()
            exit(0)
        }
    }

    /// Runs of this session that are still going, are real commands (not MCP/hook runs), are under the
    /// 4 h cap and are not servers (a listening socket in the command's process tree means "waiting for
    /// requests", not "working").
    private func liveFiniteRuns() -> Int {
        let live = AwakeRuns.candidates(
            in: runs.list(), sessionId: id, now: Date(), isRunning: { ProcessTree.isRunning(pid: $0) })
        guard !live.isEmpty else { return 0 }
        var children: [Int32: [Int32]] = [:]
        for pid in ProcessInspector.allPids() {
            if let parent = ProcessTree.parentPid(of: pid) { children[parent, default: []].append(pid) }
        }
        func isServer(_ run: RunRecord) -> Bool {
            guard let root = run.childPid else { return false }
            var stack = [root]
            var seen: Set<Int32> = []
            while let pid = stack.popLast() {
                guard seen.insert(pid).inserted else { continue }
                if PortScanner.hasListeningSocket(pid: pid) { return true }
                stack.append(contentsOf: children[pid] ?? [])
            }
            return false
        }
        return live.filter { !isServer($0) }.count
    }
}

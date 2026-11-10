import Darwin
import Foundation
import Testing
@testable import TerminatorKit

@Suite struct KillerTests {
    private func spawnSleep() throws -> Process {
        let child = Process()
        child.executableURL = URL(filePath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        return child
    }

    private func waitForExit(_ child: Process, seconds: Double) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while child.isRunning, Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        return !child.isRunning
    }

    @Test func terminateRefusesWhenStartTimeDiffers() throws {
        let child = try spawnSleep()
        defer { child.terminate(); child.waitUntilExit() }
        let snap = try #require(ProcessInspector.snapshot(pid: child.processIdentifier))
        let stale = ProcessTarget(pid: snap.pid, startTime: snap.startTime.addingTimeInterval(-10))
        #expect(Killer.terminate(stale) == .refusedStale)
        #expect(Killer.forceKill(stale) == .refusedStale)
        #expect(child.isRunning)
    }

    @Test func terminateSendsTerm() async throws {
        let child = try spawnSleep()
        defer { child.terminate(); child.waitUntilExit() }
        let snap = try #require(ProcessInspector.snapshot(pid: child.processIdentifier))
        #expect(Killer.terminate(ProcessTarget(pid: snap.pid, startTime: snap.startTime)) == .sent)
        #expect(await waitForExit(child, seconds: 1))
        #expect(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGTERM)
    }

    @Test func forceKillSendsKill() async throws {
        let child = try spawnSleep()
        defer { child.terminate(); child.waitUntilExit() }
        let snap = try #require(ProcessInspector.snapshot(pid: child.processIdentifier))
        #expect(Killer.forceKill(ProcessTarget(pid: snap.pid, startTime: snap.startTime)) == .sent)
        #expect(await waitForExit(child, seconds: 1))
        #expect(child.terminationStatus == SIGKILL)
    }

    @Test func neverSignalsLaunchdOrProcessGroup() {
        #expect(Killer.terminate(ProcessTarget(pid: 1, startTime: .now)) == .failed(errno: EPERM))
        #expect(Killer.forceKill(ProcessTarget(pid: 0, startTime: .now)) == .failed(errno: EPERM))
        #expect(Killer.terminate(ProcessTarget(pid: -1, startTime: .now)) == .failed(errno: EPERM))
    }

    private func snap(pid: Int32, uid: UInt32 = getuid(), name: String = "thing") -> ProcessSnapshot {
        ProcessSnapshot(
            pid: pid, ppid: 1, uid: uid, name: name, executablePath: nil, arguments: [], cwd: nil,
            startTime: .now, physFootprint: 0, cpuTimeNs: 0)
    }

    @Test func protectsSelfLaunchdOtherUsers() {
        let me = getuid()
        func isProtected(_ p: KillPermission) -> Bool {
            if case .protected = p { return true }
            return false
        }
        #expect(isProtected(Killer.permission(for: snap(pid: 500), selfPid: 500)))
        #expect(isProtected(Killer.permission(for: snap(pid: 1), selfPid: 500)))
        #expect(isProtected(Killer.permission(for: snap(pid: 0), selfPid: 500)))
        #expect(Killer.permission(for: snap(pid: 600, uid: me + 1), selfPid: 500, currentUid: me)
            == .protected(reason: "Owned by the system"))
        for name in ["WindowServer", "kernel_task", "loginwindow", "launchd"] {
            #expect(isProtected(Killer.permission(for: snap(pid: 700, name: name), selfPid: 500, currentUid: me)))
        }
        #expect(isProtected(Killer.permission(
            for: snap(pid: 800), selfPid: 500, currentUid: me, protectedPids: [800])))
        #expect(Killer.permission(for: snap(pid: 900), selfPid: 500, currentUid: me) == .allowed)
    }

    @Test func confirmationRules() {
        let yes: [ProcessRole] = [
            .vscodeMain, .vscodeExtensionHost, .vscodePtyHost, .claudeDesktopMain,
            .claudeCodeSession(origin: .cli), .chromeBrowser,
        ]
        let no: [ProcessRole] = [
            .chromeRenderer, .chromeGPU, .vscodeWindow, .vscodeTerminal(cwd: nil), .claudeSessionChild,
            .claudeDesktopHelper(kind: "x"), .other,
        ]
        for r in yes { #expect(Killer.needsConfirmation(r)) }
        for r in no { #expect(!Killer.needsConfirmation(r)) }
    }
}

import Darwin
import Foundation
import Testing
import TerminatorKit

/// A throwaway TERMINATOR_HOME plus a stand-in "claude" process (`sleep 600`). `cleanup()` kills
/// every keeper, caffeinate and helper process the test could have started, so nothing keeps the
/// Mac awake after a failure.
private final class AwakeSandbox: @unchecked Sendable {
    let base: URL
    let home: URL
    let pidfile: URL
    let store: SleepStateStore
    let claude = Process()
    private var extras: [Process] = []
    private var seenPids: Set<Int32> = []
    let sessionId = UUID().uuidString.lowercased()

    init(idleMinutes: Double = 0.05) throws {
        base = FileManager.default.temporaryDirectory
            .appending(path: "awake-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        home = base.appending(path: "home", directoryHint: .isDirectory)
        pidfile = base.appending(path: "legacy.pid")
        store = SleepStateStore(root: home.appending(path: "sleep", directoryHint: .isDirectory))
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        var settings = TerminatorSettings()
        settings.idleMinutes = idleMinutes
        try settings.save(to: home.appending(path: "settings.json"))
        claude.executableURL = URL(fileURLWithPath: "/bin/sleep")
        claude.arguments = ["600"]
        try claude.run()
    }

    func cleanup() {
        for s in store.all() {
            for pid in [s.keeperPid, s.caffeinatePid].compactMap({ $0 }) { kill(pid, SIGKILL) }
        }
        for pid in seenPids { kill(pid, SIGKILL) }
        for p in extras + [claude] where p.isRunning {
            p.terminate()
        }
        try? FileManager.default.removeItem(at: base)
    }

    var env: [String: String] {
        [
            "TERMINATOR_HOME": home.path,
            "TERMINATOR_CLAUDE_PID": String(claude.processIdentifier),
            "TERMINATOR_LEGACY_PIDFILE": pidfile.path,
            "TERMINATOR_KEEPER_INTERVAL": "0.5",
            "CLAUDE_CODE_SESSION_ID": "",  // never inherit the outer session's id
            "TERMINATOR_CLAUDE_SETTINGS": base.appending(path: "no-such-settings.json").path,
        ]
    }

    @discardableResult
    func hook(_ sub: String, extraEnv: [String: String] = [:]) throws -> (status: Int32, seconds: Double) {
        let p = Process()
        p.executableURL = CLIPaths.binary("terminator-awake")
        p.arguments = [sub]
        p.environment = ProcessInfo.processInfo.environment.merging(env) { $1 }.merging(extraEnv) { $1 }
        let input = Pipe()
        p.standardInput = input
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        let start = Date()
        try p.run()
        input.fileHandleForWriting.write(Data(#"{"session_id":"\#(sessionId)","cwd":"/tmp"}"#.utf8))
        try? input.fileHandleForWriting.close()
        p.waitUntilExit()
        if let s = store.read(sessionId) {
            for pid in [s.keeperPid, s.caffeinatePid].compactMap({ $0 }) { seenPids.insert(pid) }
        }
        return (p.terminationStatus, Date().timeIntervalSince(start))
    }

    var state: SleepSessionState? { store.read(sessionId) }

    /// Polls up to `timeout` seconds.
    func wait(_ timeout: Double, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return condition()
    }

    func waitForCaffeinate(_ timeout: Double = 3) -> Int32? {
        _ = wait(timeout) { state?.caffeinatePid != nil }
        guard let pid = state?.caffeinatePid else { return nil }
        seenPids.insert(pid)
        return pid
    }

    func running(_ pid: Int32) -> Bool { ProcessTree.isRunning(pid: pid) }

    /// `caffeinate` can be running a moment before macOS lists its assertion, so poll briefly.
    func holdsAssertion(_ pid: Int32, within seconds: Double = 2) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        repeat {
            if PowerAssertions.read().contains(where: { $0.pid == pid }) { return true }
            Thread.sleep(forTimeInterval: 0.05)
        } while Date() < deadline
        return false
    }

    func addRun(childPid: Int32?, termPid: Int32? = nil) throws -> RunRecord {
        let record = RunRecord(
            id: UUID().uuidString.lowercased(), command: ["make"], cwd: "/tmp",
            termPid: termPid ?? claude.processIdentifier, childPid: childPid, startedAt: .now,
            source: .claude, sessionId: sessionId, claudePid: claude.processIdentifier)
        try RunStore(root: home.appending(path: "runs", directoryHint: .isDirectory)).create(record)
        return record
    }

    func endRun(_ r: RunRecord) throws {
        var r = r
        r.endedAt = .now
        try RunStore(root: home.appending(path: "runs", directoryHint: .isDirectory)).update(r)
    }
}

private func withAwake<T>(idleMinutes: Double = 0.05, _ body: (AwakeSandbox) throws -> T) throws -> T {
    let sandbox = try AwakeSandbox(idleMinutes: idleMinutes)
    defer { sandbox.cleanup() }
    return try body(sandbox)
}

@Suite(.serialized) struct AwakeTests {
    @Test func promptStartsKeeperAndCaffeinate() throws {
        try withAwake { sb in
            let r = try sb.hook("prompt")
            #expect(r.status == 0)
            #expect(r.seconds < 1)  // generous: the hook budget is ~50 ms, but CI machines vary
            let pid = try #require(sb.waitForCaffeinate(2))
            #expect(sb.state?.turnActive == true)
            #expect(sb.state?.claudePid == sb.claude.processIdentifier)
            #expect(sb.state?.keeperPid != nil)
            #expect(sb.holdsAssertion(pid))
            // A second prompt reuses the keeper.
            let keeper = sb.state?.keeperPid
            try sb.hook("prompt")
            #expect(sb.state?.keeperPid == keeper)
        }
    }

    @Test func stopEndsCaffeinateWhenNoRuns() throws {
        try withAwake(idleMinutes: 10) { sb in
            try sb.hook("prompt")
            let pid = try #require(sb.waitForCaffeinate())
            #expect(sb.running(pid))
            try sb.hook("stop")
            #expect(sb.wait(4) { !sb.running(pid) })
            #expect(sb.wait(2) { sb.state == nil })
        }
    }

    @Test func idleExpiryEndsCaffeinate() throws {
        try withAwake { sb in
            try sb.hook("prompt")
            let pid = try #require(sb.waitForCaffeinate())
            #expect(sb.wait(8) { !sb.running(pid) })
            #expect(sb.state == nil)
        }
    }

    @Test func activityResetsIdleTimer() throws {
        try withAwake { sb in
            let start = Date()
            try sb.hook("prompt")
            let pid = try #require(sb.waitForCaffeinate())
            Thread.sleep(forTimeInterval: max(0, 2 - Date().timeIntervalSince(start)))
            try sb.hook("activity")
            let activityAt = Date()
            Thread.sleep(forTimeInterval: max(0, 4.2 - Date().timeIntervalSince(start)))
            // 4.2 s after the prompt but only ~2.2 s after the activity: still inside the 3 s limit.
            #expect(Date().timeIntervalSince(activityAt) < 2.9)
            #expect(sb.running(pid))
            #expect(sb.wait(6) { !sb.running(pid) })
        }
    }

    @Test func finiteRunKeepsAwakeAfterStop() throws {
        try withAwake(idleMinutes: 10) { sb in
            let run = try sb.addRun(childPid: nil)
            try sb.hook("prompt")
            let pid = try #require(sb.waitForCaffeinate())
            try sb.hook("stop")
            Thread.sleep(forTimeInterval: 2)
            #expect(sb.running(pid))
            try sb.endRun(run)
            #expect(sb.wait(4) { !sb.running(pid) })
        }
    }

    @Test func listeningRunDoesNotKeepAwake() throws {
        try withAwake(idleMinutes: 10) { sb in
            // The test process plays the run's child and holds a listening socket.
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            defer { close(fd) }
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_addr.s_addr = UInt32(INADDR_LOOPBACK).bigEndian
            let bound = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            #expect(bound == 0)
            #expect(listen(fd, 1) == 0)
            #expect(PortScanner.hasListeningSocket(pid: getpid()))

            _ = try sb.addRun(childPid: getpid())
            try sb.hook("prompt")
            let pid = try #require(sb.waitForCaffeinate())
            try sb.hook("stop")
            #expect(sb.wait(4) { !sb.running(pid) })
        }
    }

    @Test func claudeDeathEndsCaffeinate() throws {
        try withAwake(idleMinutes: 10) { sb in
            try sb.hook("prompt")
            let pid = try #require(sb.waitForCaffeinate())
            sb.claude.terminate()
            sb.claude.waitUntilExit()
            #expect(sb.wait(4) { !sb.running(pid) })
        }
    }

    @Test func endStopsKeeperAndRemovesState() throws {
        try withAwake(idleMinutes: 10) { sb in
            try sb.hook("prompt")
            let pid = try #require(sb.waitForCaffeinate())
            try sb.hook("end")
            #expect(sb.state == nil)
            #expect(sb.wait(4) { !sb.running(pid) })
        }
    }

    @Test func legacyPidfileCaffeinateIsKilled() throws {
        try withAwake { sb in
            let legacy = Process()
            legacy.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
            legacy.arguments = ["-i", "-t", "600"]
            try legacy.run()
            defer { if legacy.isRunning { legacy.terminate() } }
            try "\(legacy.processIdentifier)\n".write(to: sb.pidfile, atomically: true, encoding: .utf8)
            try sb.hook("prompt")
            #expect(sb.wait(3) { !legacy.isRunning })
            #expect(!FileManager.default.fileExists(atPath: sb.pidfile.path))
        }
    }

    @Test func legacyPidfileForOtherProcessIsLeftAlone() throws {
        try withAwake { sb in
            try "\(sb.claude.processIdentifier)\n".write(to: sb.pidfile, atomically: true, encoding: .utf8)
            try sb.hook("prompt")
            #expect(sb.claude.isRunning)
            #expect(FileManager.default.fileExists(atPath: sb.pidfile.path))
        }
    }

    @Test func awakeWithUnwritableHomeExitsZero() throws {
        try withAwake { sb in
            for sub in ["prompt", "activity", "stop", "end"] {
                let r = try sb.hook(sub, extraEnv: ["TERMINATOR_HOME": "/dev/null/nope"])
                #expect(r.status == 0)
                #expect(r.seconds < 1)
            }
            #expect(sb.state == nil)
        }
    }

    @Test func hookWithGarbageInputExitsZero() throws {
        try withAwake { sb in
            let p = Process()
            p.executableURL = CLIPaths.binary("terminator-awake")
            p.arguments = ["prompt"]
            p.environment = ProcessInfo.processInfo.environment.merging(sb.env) { $1 }
            let input = Pipe()
            p.standardInput = input
            try p.run()
            input.fileHandleForWriting.write(Data("not json".utf8))
            try? input.fileHandleForWriting.close()
            p.waitUntilExit()
            #expect(p.terminationStatus == 0)
            #expect(sb.store.all().isEmpty)
        }
    }

    @Test func integrationCommandRoundTrip() throws {
        try withAwake { sb in
            let settings = sb.base.appending(path: "settings.json")
            try #"{"model":"opus"}"#.appending("\n").write(to: settings, atomically: true, encoding: .utf8)
            // install refuses to point Claude at binaries that are not there, so give it executable stubs.
            let bin = sb.base.appending(path: "bin", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            for tool in ["term-claude", "terminator-awake"] {
                try Data("#!/bin/sh\n".utf8).write(to: bin.appending(path: tool))
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appending(path: tool).path)
            }
            func run(_ args: [String]) throws -> (Int32, String) {
                let p = Process()
                p.executableURL = CLIPaths.binary("terminator-awake")
                p.arguments = ["integration"] + args + [
                    "--settings", settings.path, "--bin-dir", bin.path,
                    "--state", sb.base.appending(path: "int.json").path,
                ]
                let out = Pipe()
                p.standardOutput = out
                try p.run()
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                return (p.terminationStatus, String(decoding: data, as: UTF8.self))
            }
            let (st, installOut) = try run(["install", "--term", "--keep-awake"])
            #expect(st == 0 && installOut.contains("Backup"))
            let status = try run(["status"]).1
            #expect(status.contains("term: on") && status.contains("keep-awake: on"))
            #expect(try run(["preview", "--term"]).1.contains("CLAUDE_CODE_SHELL_PREFIX"))
            #expect(try run(["uninstall"]).0 == 0)
            #expect(try run(["status"]).1.contains("keep-awake: off"))
        }
    }
}

import Darwin
import Foundation
import Testing
@testable import TerminatorKit

@Suite struct ProcessInspectorTests {
    @Test func snapshotOfChildHasArgsCwdAndStart() throws {
        try withTempDir { dir in
            let child = Process()
            child.executableURL = URL(filePath: "/bin/sleep")
            child.arguments = ["30"]
            child.currentDirectoryURL = dir
            try child.run()
            defer { child.terminate(); child.waitUntilExit() }
            let snap = try #require(ProcessInspector.snapshot(pid: child.processIdentifier))
            #expect(snap.arguments == ["/bin/sleep", "30"])
            #expect(snap.cwd.map { URL(filePath: $0).resolvingSymlinksInPath().path }
                == dir.resolvingSymlinksInPath().path)
            #expect(abs(snap.startTime.timeIntervalSinceNow) < 2)
            #expect(snap.ppid == getpid())
            #expect(snap.name == "sleep")
            #expect(snap.uid == getuid())
            #expect(ProcessInspector.isAlive(pid: snap.pid, startTime: snap.startTime))
            #expect(ProcessInspector.ancestors(of: snap.pid).first?.pid == getpid())
        }
    }

    @Test func allPidsIsCompleteEnoughToIncludeLaunchdAndSelf() {
        let pids = ProcessInspector.allPids()
        #expect(pids.contains(getpid()))
        #expect(pids.contains(1))
        #expect(pids.contains(getppid()))
    }

    @Test func isAliveFalseForDifferentStartTime() {
        let me = getpid()
        let start = ProcessInspector.snapshot(pid: me)?.startTime
        #expect(ProcessInspector.isAlive(pid: me, startTime: start))
        #expect(ProcessInspector.isAlive(pid: me, startTime: nil))
        #expect(!ProcessInspector.isAlive(pid: me, startTime: Date(timeIntervalSince1970: 1_000_000)))
        #expect(!ProcessInspector.isAlive(pid: 999_999, startTime: nil))
    }

    @Test func cpuPercentMath() {
        #expect(ProcessSampler.cpuPercent(prevNs: 0, nowNs: 1_000_000_000, wallInterval: 2) == 50)
        #expect(ProcessSampler.cpuPercent(prevNs: 5, nowNs: 1, wallInterval: 2) == 0)
        #expect(ProcessSampler.cpuPercent(prevNs: 0, nowNs: 1, wallInterval: 0) == 0)
    }

    @Test func machTickConversionDoesNotOverflow() {
        // Apple Silicon timebase 125/3 with a huge tick count.
        let ns = MachTime.nanoseconds(fromTicks: 1 << 60, numer: 125, denom: 3)
        #expect(ns > 0)
        #expect(MachTime.nanoseconds(fromTicks: 24, numer: 125, denom: 3) == 1000)
    }

    @Test func samplerReportsSelfAndZeroFirstPercent() throws {
        let sampler = ProcessSampler()
        let first = sampler.sample()
        let me = try #require(first.first { $0.id == getpid() })
        #expect(me.cpuPercent == 0)
        #expect(me.snapshot.physFootprint > 0)
        // Burn a little CPU, then the second sample should see non-negative usage.
        var x = 0.0
        for i in 0..<2_000_000 { x += Double(i).squareRoot() }
        #expect(x > 0)
        let second = sampler.sample()
        let me2 = try #require(second.first { $0.id == getpid() })
        #expect(me2.cpuPercent >= 0)
    }
}

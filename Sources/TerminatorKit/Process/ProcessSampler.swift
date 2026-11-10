import Foundation
import Synchronization

public struct ProcessSample: Sendable, Identifiable {
    public let snapshot: ProcessSnapshot
    /// Percent of one core since the previous sample (like Activity Monitor); 0 for a pid's first sample.
    public let cpuPercent: Double
    public var id: Int32 { snapshot.pid }

    public init(snapshot: ProcessSnapshot, cpuPercent: Double) {
        self.snapshot = snapshot
        self.cpuPercent = cpuPercent
    }
}

/// Samples every process and turns cumulative CPU time into a percentage between calls.
public final class ProcessSampler: Sendable {
    private struct Previous {
        let startTime: Date
        let cpuNs: UInt64
        let uptime: TimeInterval
    }

    private let previous = Mutex<[Int32: Previous]>([:])

    public init() {}

    public func sample() -> [ProcessSample] {
        var taken: [(ProcessSnapshot, TimeInterval)] = []
        for pid in ProcessInspector.allPids() {
            let uptime = ProcessInfo.processInfo.systemUptime
            if let snap = ProcessInspector.snapshot(pid: pid) { taken.append((snap, uptime)) }
        }
        return previous.withLock { prev in
            var next: [Int32: Previous] = [:]
            next.reserveCapacity(taken.count)
            var samples: [ProcessSample] = []
            samples.reserveCapacity(taken.count)
            for (snap, uptime) in taken {
                var percent = 0.0
                // Only compare against the same incarnation of the pid (same start time).
                if let old = prev[snap.pid], old.startTime == snap.startTime {
                    percent = Self.cpuPercent(prevNs: old.cpuNs, nowNs: snap.cpuTimeNs, wallInterval: uptime - old.uptime)
                }
                next[snap.pid] = Previous(startTime: snap.startTime, cpuNs: snap.cpuTimeNs, uptime: uptime)
                samples.append(ProcessSample(snapshot: snap, cpuPercent: percent))
            }
            prev = next
            return samples
        }
    }

    /// CPU use as a percentage of one core over `wallInterval` seconds.
    public static func cpuPercent(prevNs: UInt64, nowNs: UInt64, wallInterval: TimeInterval) -> Double {
        guard wallInterval > 0, nowNs >= prevNs else { return 0 }
        return Double(nowNs - prevNs) / (wallInterval * 1_000_000_000) * 100
    }
}

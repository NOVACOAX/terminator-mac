import Darwin
import Foundation
import Synchronization

enum MemoryPressure: Sendable {
    case normal, warning, critical

    var label: String {
        switch self {
        case .normal: "Normal"
        case .warning: "Elevated"
        case .critical: "High"
        }
    }
}

/// Whole-machine CPU load and memory figures, read through Mach / sysctl.
struct SystemStats: Sendable {
    var cpuPercent = 0.0  // 0...100 across all cores
    var memoryUsed: UInt64 = 0
    var memoryTotal: UInt64 = ProcessInfo.processInfo.physicalMemory
    var pressure = MemoryPressure.normal
}

final class SystemStatsReader: Sendable {
    private let previous = Mutex<(busy: UInt64, total: UInt64)?>(nil)

    func read() -> SystemStats {
        var stats = SystemStats()
        stats.cpuPercent = cpu()
        stats.memoryUsed = memoryUsed()
        stats.pressure = pressure()
        return stats
    }

    private func cpu() -> Double {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let user = UInt64(info.cpu_ticks.0), system = UInt64(info.cpu_ticks.1)
        let idle = UInt64(info.cpu_ticks.2), nice = UInt64(info.cpu_ticks.3)
        let busy = user + system + nice
        let total = busy + idle
        return previous.withLock { prev in
            defer { prev = (busy, total) }
            guard let prev, total > prev.total else { return 0 }
            return Double(busy - prev.busy) / Double(total - prev.total) * 100
        }
    }

    private func memoryUsed() -> UInt64 {
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        // Like Activity Monitor: app memory + wired + compressed.
        let pages = UInt64(info.internal_page_count) &- UInt64(info.purgeable_count)
            &+ UInt64(info.wire_count) &+ UInt64(info.compressor_page_count)
        return pages * UInt64(getpagesize())
    }

    private func pressure() -> MemoryPressure {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return .normal }
        switch level {
        case 4: return .critical
        case 2: return .warning
        default: return .normal
        }
    }
}

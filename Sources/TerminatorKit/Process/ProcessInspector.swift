import Darwin
import Foundation

/// A point-in-time description of one process.
public struct ProcessSnapshot: Sendable, Hashable, Identifiable {
    public let pid: Int32
    public let ppid: Int32
    public let uid: UInt32
    public let name: String
    public let executablePath: String?
    public let arguments: [String]
    public let cwd: String?
    public let startTime: Date
    public let physFootprint: UInt64
    public let cpuTimeNs: UInt64
    public var id: Int32 { pid }

    public init(
        pid: Int32, ppid: Int32, uid: UInt32, name: String, executablePath: String?,
        arguments: [String], cwd: String?, startTime: Date, physFootprint: UInt64, cpuTimeNs: UInt64
    ) {
        self.pid = pid
        self.ppid = ppid
        self.uid = uid
        self.name = name
        self.executablePath = executablePath
        self.arguments = arguments
        self.cwd = cwd
        self.startTime = startTime
        self.physFootprint = physFootprint
        self.cpuTimeNs = cpuTimeNs
    }
}

/// Converts mach absolute-time ticks (as reported by `proc_pid_rusage`) to nanoseconds.
enum MachTime {
    private static let timebase: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (UInt64(info.numer), UInt64(max(info.denom, 1)))
    }()

    static func nanoseconds(fromTicks ticks: UInt64) -> UInt64 {
        nanoseconds(fromTicks: ticks, numer: timebase.numer, denom: timebase.denom)
    }

    /// Split into quotient and remainder so large tick counts cannot overflow `UInt64`.
    static func nanoseconds(fromTicks ticks: UInt64, numer: UInt64, denom: UInt64) -> UInt64 {
        (ticks / denom) &* numer &+ (ticks % denom) &* numer / denom
    }
}

/// Read-only inspection of running processes through libproc and sysctl.
public enum ProcessInspector {
    /// Every pid currently known to the kernel.
    public static func allPids() -> [Int32] {
        // Unlike proc_listpids, proc_listallpids returns a pid *count*, not a byte count.
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(estimate) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
        guard count > 0 else { return [] }
        return pids.prefix(Int(count)).filter { $0 > 0 }
    }

    /// Snapshot of `pid`, or nil when it does not exist. Fields the caller may not read
    /// (arguments, cwd, resource usage of other users' processes) are left empty/nil/0.
    public static func snapshot(pid: Int32) -> ProcessSnapshot? {
        guard let basic = basicInfo(pid) else { return nil }
        let path = ProcessTree.executablePath(of: pid)
        let base = path.flatMap { $0.split(separator: "/").last.map(String.init) }
        var footprint: UInt64 = 0
        var cpu: UInt64 = 0
        if let usage = rusage(pid) {
            footprint = usage.ri_phys_footprint
            cpu = MachTime.nanoseconds(fromTicks: usage.ri_user_time &+ usage.ri_system_time)
        }
        return ProcessSnapshot(
            pid: pid, ppid: basic.ppid, uid: basic.uid, name: base ?? basic.name,
            executablePath: path, arguments: arguments(pid), cwd: cwd(pid),
            startTime: basic.start, physFootprint: footprint, cpuTimeNs: cpu)
    }

    private struct Basic {
        let ppid: Int32
        let uid: UInt32
        let name: String
        let start: Date
    }

    /// ppid/uid/name/start time from `PROC_PIDTBSDINFO`, falling back to `sysctl(KERN_PROC_PID)`
    /// for processes libproc will not describe (e.g. other users' processes in a sandbox).
    private static func basicInfo(_ pid: Int32) -> Basic? {
        if let info = ProcessTree.bsdInfo(pid) {
            let kernelName = withUnsafeBytes(of: info.pbi_name) { cString($0) }
            let commName = withUnsafeBytes(of: info.pbi_comm) { cString($0) }
            return Basic(
                ppid: Int32(truncatingIfNeeded: info.pbi_ppid), uid: info.pbi_uid,
                name: kernelName.isEmpty ? commName : kernelName,
                start: date(sec: Int64(info.pbi_start_tvsec), usec: Int64(info.pbi_start_tvusec)))
        }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var kp = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        guard sysctl(&mib, 4, &kp, &size, nil, 0) == 0, size >= MemoryLayout<kinfo_proc>.size, kp.kp_proc.p_pid == pid
        else { return nil }
        let comm = withUnsafeBytes(of: kp.kp_proc.p_comm) { cString($0) }
        return Basic(
            ppid: kp.kp_eproc.e_ppid, uid: kp.kp_eproc.e_ucred.cr_uid, name: comm,
            start: date(sec: Int64(kp.kp_proc.p_starttime.tv_sec), usec: Int64(kp.kp_proc.p_starttime.tv_usec)))
    }

    private static func date(sec: Int64, usec: Int64) -> Date {
        Date(timeIntervalSince1970: TimeInterval(sec) + TimeInterval(usec) / 1_000_000)
    }

    /// True when `pid` exists and, if `startTime` is given, started at that time (±1 s), so a
    /// recycled pid is not mistaken for the original process.
    public static func isAlive(pid: Int32, startTime: Date?) -> Bool {
        guard pid > 0, let basic = basicInfo(pid) else { return false }
        guard let startTime else { return true }
        return abs(basic.start.timeIntervalSince(startTime)) < 1
    }

    /// Ancestors of `pid`, nearest first, as snapshots (stops before launchd).
    public static func ancestors(of pid: Int32) -> [ProcessSnapshot] {
        ProcessTree.ancestorPids(of: pid).compactMap { snapshot(pid: $0) }
    }

    // MARK: - Readers

    private static func cString(_ raw: UnsafeRawBufferPointer) -> String {
        String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
    }

    private static func rusage(_ pid: Int32) -> rusage_info_v4? {
        var usage = rusage_info_v4()
        let rc = withUnsafeMutablePointer(to: &usage) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        return rc == 0 ? usage : nil
    }

    private static func cwd(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { cString($0) }
        return path.isEmpty ? nil : path
    }

    /// argv via `KERN_PROCARGS2`: `int32 argc`, exec path, NUL padding, then `argc` NUL-terminated strings.
    private static func arguments(_ pid: Int32) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        let argc = buffer.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        var index = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 }  // exec path
        while index < size, buffer[index] == 0 { index += 1 }  // padding
        var result: [String] = []
        while result.count < argc, index < size {
            var end = index
            while end < size, buffer[end] != 0 { end += 1 }
            result.append(String(decoding: buffer[index..<end], as: UTF8.self))
            index = end + 1
        }
        return result
    }
}

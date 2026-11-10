import Darwin

/// Read-only helpers for walking the process tree.
public enum ProcessTree {
    /// Parent pid of `pid`, or nil when the process does not exist.
    public static func parentPid(of pid: Int32) -> Int32? {
        guard let info = bsdInfo(pid) else { return nil }
        return Int32(truncatingIfNeeded: info.pbi_ppid)
    }

    /// Full path of the executable `pid` is running, or nil when it cannot be read.
    public static func executablePath(of pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }

    /// Short process name (`p_comm` style, truncated by the kernel), or nil when unreadable.
    public static func processName(of pid: Int32) -> String? {
        guard var info = bsdInfo(pid) else { return nil }
        return withUnsafeBytes(of: &info.pbi_name) { raw in
            let name = String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
            return name.isEmpty ? nil : name
        }
    }

    /// Ancestors of `pid`, nearest first. Stops before pid 1 (launchd) and on cycles.
    public static func ancestorPids(of pid: Int32) -> [Int32] {
        var result: [Int32] = []
        var seen: Set<Int32> = [pid]
        var current = pid
        while let parent = parentPid(of: current), parent > 1, seen.insert(parent).inserted {
            result.append(parent)
            current = parent
        }
        return result
    }

    /// Nearest ancestor of `pid` whose executable basename (or kernel process name) equals `basename`.
    public static func nearestAncestor(of pid: Int32, basename: String) -> Int32? {
        for ancestor in ancestorPids(of: pid) {
            if let path = executablePath(of: ancestor), lastComponent(path) == basename { return ancestor }
            if let name = processName(of: ancestor), name == basename { return ancestor }
        }
        return nil
    }

    /// Nearest ancestor that is the Claude CLI: basename `claude`, or the native install's
    /// version-named binary under `.../claude/versions/<version>`.
    public static func nearestClaude(of pid: Int32) -> Int32? {
        if let found = nearestAncestor(of: pid, basename: "claude") { return found }
        return ancestorPids(of: pid).first { executablePath(of: $0)?.contains("/claude/versions/") == true }
    }

    /// True when `pid` exists and is not a zombie (a killed child nobody has waited for yet).
    public static func isRunning(pid: Int32) -> Bool {
        guard pid > 0, let info = bsdInfo(pid) else { return false }
        return info.pbi_status != 5  // SZOMB
    }

    private static func lastComponent(_ path: String) -> Substring {
        path.split(separator: "/", omittingEmptySubsequences: true).last ?? ""
    }

    static func bsdInfo(_ pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let n = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        return n == size ? info : nil
    }
}

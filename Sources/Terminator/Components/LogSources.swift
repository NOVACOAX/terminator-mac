import Darwin
import Foundation
import SwiftUI
import TerminatorKit

/// Where a listening process's output can be read from.
enum LogSource: Equatable {
    case run(RunRecord, URL)
    case file(URL)
    case unifiedLog(pid: Int32)
}

@MainActor
enum LogSourceResolver {
    /// Priority: a live `term` run in the process's tree, then a regular file on fd 1/2, then the unified log.
    static func resolve(pid: Int32, runs: [RunRecord], model: AppModel) -> LogSource {
        var lineage: Set<Int32> = [pid]
        var current = model.processIndex[pid]
        while let p = current, p.snapshot.ppid > 1 {
            guard lineage.insert(p.snapshot.ppid).inserted else { break }
            current = model.processIndex[p.snapshot.ppid]
        }
        let store = RunStore()
        if let run = runs.last(where: { r in
            r.endedAt == nil && (lineage.contains(r.termPid) || r.childPid.map(lineage.contains) == true)
        }) {
            return .run(run, store.outputURL(id: run.id))
        }
        if let file = redirectedFile(pid: pid) { return .file(file) }
        return .unifiedLog(pid: pid)
    }

    /// Path of the regular file stdout or stderr points to, via `PROC_PIDFDVNODEPATHINFO`.
    static func redirectedFile(pid: Int32) -> URL? {
        for fd: Int32 in [1, 2] {
            var info = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            guard proc_pidfdinfo(pid, fd, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { continue }
            let path = withUnsafeBytes(of: info.pvip.vip_path) { raw in
                String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
            }
            guard !path.isEmpty, !path.hasPrefix("/dev/") else { continue }
            var st = stat()
            if stat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG { return URL(fileURLWithPath: path) }
        }
        return nil
    }
}

/// `log stream` for one pid, written to a temp file that `LogView` tails. Lives only while the
/// detail is open: the child process is killed and the file deleted on stop.
final class LogStreamSession: @unchecked Sendable {
    let url: URL
    private let process = Process()
    private let pipe = Pipe()
    private var handle: FileHandle?

    init(pid: Int32) {
        url = FileManager.default.temporaryDirectory
            .appending(path: "terminator-log-\(pid)-\(UUID().uuidString).log", directoryHint: .notDirectory)
        FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        handle = try? FileHandle(forWritingTo: url)
        process.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        process.arguments = ["stream", "--style", "compact", "--predicate", "processID == \(pid)"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let sink = handle
        pipe.fileHandleForReading.readabilityHandler = { reader in
            let data = reader.availableData
            guard !data.isEmpty else {
                reader.readabilityHandler = nil
                return
            }
            // Drop the two header lines `log stream` always prints, so "no output" stays detectable.
            let text = String(decoding: data, as: UTF8.self)
                .split(separator: "\n", omittingEmptySubsequences: true)
                .filter { !$0.hasPrefix("Filtering the log data") && !$0.hasPrefix("Timestamp ") }
                .joined(separator: "\n")
            if !text.isEmpty { try? sink?.write(contentsOf: Data((text + "\n").utf8)) }
        }
        try? process.run()
    }

    func stop() {
        pipe.fileHandleForReading.readabilityHandler = nil
        if process.isRunning { process.terminate() }
        try? handle?.close()
        handle = nil
        try? FileManager.default.removeItem(at: url)
    }
}

private struct UnifiedLogView: View {
    let pid: Int32
    @State private var session: LogStreamSession?

    var body: some View {
        Group {
            if let session {
                LogView(url: session.url, emptyMessage: LogCopy.terminalOnly).id(session.url)
            } else {
                Color.clear
            }
        }
        .onAppear { if session == nil { session = LogStreamSession(pid: pid) } }
        .onDisappear {
            session?.stop()
            session = nil
        }
    }
}

enum LogCopy {
    static let terminalOnly =
        "This program is printing to a terminal window. Start it with `term` to see its output here."
}

/// The output of whatever `source` points at.
struct SourceLogView: View {
    let source: LogSource

    var body: some View {
        switch source {
        case .run(_, let url): LogView(url: url).id(url)
        case .file(let url): LogView(url: url, emptyMessage: LogCopy.terminalOnly).id(url)
        case .unifiedLog(let pid): UnifiedLogView(pid: pid).id(pid)
        }
    }
}

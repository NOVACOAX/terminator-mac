import Darwin
import Foundation
import TerminatorKit

// MARK: - fork (unavailable in Swift's Darwin overlay, but needed for the detached relay)

@_silgen_name("fork") func cFork() -> Int32

// MARK: - Signals

/// Write end of the self-pipe. Written from the signal handler, so it is a plain global.
nonisolated(unsafe) var signalPipeWriteFD: Int32 = -1

private let signalHandler: @convention(c) (Int32) -> Void = { sig in
    let saved = errno
    var byte = UInt8(truncatingIfNeeded: sig)
    _ = write(signalPipeWriteFD, &byte, 1)
    errno = saved
}

/// Installs handlers (not SIG_IGN, which a child would inherit) that report each signal on a self-pipe.
/// Returns the read end, or -1 if the pipe could not be created.
func installSignalHandlers(_ signals: [Int32]) -> Int32 {
    var fds: [Int32] = [0, 0]
    guard pipe(&fds) == 0 else { return -1 }
    for fd in fds {
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    }
    signalPipeWriteFD = fds[1]
    for sig in signals {
        var action = sigaction()
        action.__sigaction_u.__sa_handler = signalHandler
        sigemptyset(&action.sa_mask)
        action.sa_flags = 0
        sigaction(sig, &action, nil)
    }
    return fds[0]
}

/// Reads and returns the signal numbers queued on the self-pipe.
func drainSignals(_ fd: Int32) -> [Int32] {
    var bytes = [UInt8](repeating: 0, count: 64)
    var result: [Int32] = []
    while true {
        let n = read(fd, &bytes, bytes.count)
        if n <= 0 { break }
        result.append(contentsOf: bytes[0..<n].map { Int32($0) })
    }
    return result
}

// MARK: - IO helpers

let relayBufferSize = 64 * 1024

/// Writes every byte, riding out EINTR and a non-blocking descriptor. False when the peer is gone.
func writeAll(_ fd: Int32, _ buffer: UnsafeRawPointer, _ count: Int) -> Bool {
    var offset = 0
    while offset < count {
        let n = write(fd, buffer + offset, count - offset)
        if n > 0 {
            offset += n
        } else if n < 0 && errno == EINTR {
            continue
        } else if n < 0 && errno == EAGAIN {
            var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            _ = poll(&p, 1, -1)
        } else {
            return false
        }
    }
    return true
}

func monotonicMillis() -> Int64 {
    Int64(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / 1_000_000)
}

/// Maps a `waitpid` status to the shell convention: exit code, or 128 + signal.
func exitCode(fromWaitStatus status: Int32) -> Int32 {
    let signal = status & 0x7f
    return signal == 0 ? (status >> 8) & 0xff : 128 + signal
}

// MARK: - Recorder

/// Best-effort persistence of one run. Every failure silently disables recording.
final class Recorder {
    static let logCap = 5 * 1024 * 1024

    private let store: RunStore
    private var record: RunRecord
    private var logFD: Int32 = -1
    private var logged = 0
    private var savedTruncated = false
    private(set) var active = false

    init(record: RunRecord) {
        self.record = record
        self.store = RunStore()
    }

    /// Creates `meta.json` and opens `output.log`. Call once the child is running.
    func begin(childPid: Int32) {
        record.childPid = childPid
        guard let logURL = try? store.create(record) else { return }
        active = true
        logFD = open(logURL.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o644)
    }

    func append(_ buffer: UnsafeRawPointer, _ count: Int) {
        guard logFD >= 0 else { return }
        let take = min(count, max(Self.logCap - logged, 0))
        if take < count { record.truncated = true }
        guard take > 0 else { return }
        if writeAll(logFD, buffer, take) {
            logged += take
        } else {
            closeLog()
        }
    }

    func childExited(code: Int32) {
        guard active else { return }
        record.endedAt = Date()
        record.exitCode = code
        flush()
    }

    /// Persists `truncated` if it changed after the exit update.
    func finish() {
        guard active, record.truncated != savedTruncated else { return }
        flush()
    }

    func closeLog() {
        if logFD >= 0 { close(logFD) }
        logFD = -1
    }

    private func flush() {
        savedTruncated = record.truncated
        try? store.update(record)
    }
}

// MARK: - Pipe mode

struct PipeStream {
    var readFD: Int32
    let destination: Int32
    var open = true
}

/// Where to send forwarded signals: the child's own group, or just the child (when it shares ours).
struct SignalTarget {
    let pid: pid_t
    let ownGroup: Bool

    func forward(_ sig: Int32) {
        if ownGroup {
            kill(-pid, sig)
        } else if sig != SIGINT {
            // Same process group as term: the tty already delivered the Ctrl-C to the child.
            kill(pid, sig)
        }
    }
}

/// Copies the child's stdout/stderr pipes to fds 1/2 byte for byte and into the log, until the child
/// exits and its pipes close. Pipes still open 100 ms after the child exits (lingering grandchildren)
/// are handed to a detached relay process. Returns the child's exit status.
func relayPipes(
    pid: pid_t, outFD: Int32, errFD: Int32, sigFD: Int32, target: SignalTarget, recorder: Recorder
) -> Int32 {
    var streams = [PipeStream(readFD: outFD, destination: 1), PipeStream(readFD: errFD, destination: 2)]
    let buffer = UnsafeMutableRawPointer.allocate(byteCount: relayBufferSize, alignment: 16)
    var status: Int32?
    var deadline: Int64 = 0
    let linger: Int64 = 100

    func reap() {
        guard status == nil else { return }
        var raw: Int32 = 0
        if waitpid(pid, &raw, WNOHANG) == pid {
            let code = exitCode(fromWaitStatus: raw)
            status = code
            recorder.childExited(code: code)
            deadline = monotonicMillis() + linger
        }
    }

    loop: while true {
        var pfds = [pollfd(fd: sigFD, events: Int16(POLLIN), revents: 0)]
        var indices: [Int] = []
        for (i, s) in streams.enumerated() where s.open {
            pfds.append(pollfd(fd: s.readFD, events: Int16(POLLIN), revents: 0))
            indices.append(i)
        }
        var timeout: Int32 = -1
        if status != nil {
            if indices.isEmpty { break loop }
            let remaining = deadline - monotonicMillis()
            if remaining <= 0 { break loop }
            timeout = Int32(remaining)
        }
        if poll(&pfds, nfds_t(pfds.count), timeout) < 0 {
            if errno == EINTR { continue }
            break loop
        }
        if pfds[0].revents != 0 {
            for sig in drainSignals(sigFD) where sig != SIGCHLD && sig != SIGPIPE && status == nil {
                target.forward(sig)
            }
            reap()
        }
        for k in 1..<pfds.count where pfds[k].revents != 0 {
            let i = indices[k - 1]
            let n = read(streams[i].readFD, buffer, relayBufferSize)
            if n > 0 {
                if !writeAll(streams[i].destination, buffer, n) {
                    // Downstream closed: close our read end so the child sees EPIPE like it would without us.
                    close(streams[i].readFD)
                    streams[i].open = false
                }
                recorder.append(buffer, n)
            } else if n == 0 || (errno != EINTR && errno != EAGAIN) {
                close(streams[i].readFD)
                streams[i].open = false
            }
        }
        reap()
    }

    // The loop can only stop early on a poll failure; still collect the child.
    while status == nil {
        var raw: Int32 = 0
        let r = waitpid(pid, &raw, 0)
        if r == pid {
            let code = exitCode(fromWaitStatus: raw)
            status = code
            recorder.childExited(code: code)
        } else if r < 0 && errno != EINTR {
            status = 1
        }
    }
    recorder.finish()

    let lingering = streams.filter { $0.open }
    if !lingering.isEmpty {
        recorder.closeLog()
        let relayPid = cFork()
        if relayPid == 0 {
            detachedRelay(lingering, sigFD: sigFD, buffer: buffer)
            _exit(0)
        }
        for s in lingering { close(s.readFD) }
    }
    return status ?? 1
}

/// Runs in a forked, `setsid`'d process: keeps copying the still-open pipes until EOF. No logging.
private func detachedRelay(_ input: [PipeStream], sigFD: Int32, buffer: UnsafeMutableRawPointer) {
    setsid()
    for sig in [SIGINT, SIGTERM, SIGHUP, SIGPIPE, SIGCHLD, SIGWINCH] { signal(sig, SIG_DFL) }
    close(sigFD)
    let devnull = open("/dev/null", O_RDONLY)
    if devnull >= 0 { dup2(devnull, 0); close(devnull) }

    var streams = input
    while streams.contains(where: { $0.open }) {
        var pfds: [pollfd] = []
        var indices: [Int] = []
        for (i, s) in streams.enumerated() where s.open {
            pfds.append(pollfd(fd: s.readFD, events: Int16(POLLIN), revents: 0))
            indices.append(i)
        }
        if poll(&pfds, nfds_t(pfds.count), -1) < 0 {
            if errno == EINTR { continue }
            return
        }
        for k in 0..<pfds.count where pfds[k].revents != 0 {
            let i = indices[k]
            let n = read(streams[i].readFD, buffer, relayBufferSize)
            if n > 0 {
                if !writeAll(streams[i].destination, buffer, n) {
                    close(streams[i].readFD)
                    streams[i].open = false
                }
            } else if n == 0 || (errno != EINTR && errno != EAGAIN) {
                close(streams[i].readFD)
                streams[i].open = false
            }
        }
    }
}

// MARK: - Opportunistic prune

/// At most once an hour, prune old runs in a detached background process.
func pruneIfDue() {
    let marker = TerminatorPaths.home.appendingPathComponent(".last-prune").path
    var st = stat()
    if stat(marker, &st) == 0, time(nil) - st.st_mtimespec.tv_sec < 3600 { return }
    let fd = open(marker, O_WRONLY | O_CREAT | O_CLOEXEC, 0o644)
    guard fd >= 0 else { return }
    futimes(fd, nil)
    close(fd)

    if cFork() == 0 {
        setsid()
        let devnull = open("/dev/null", O_RDWR)
        if devnull >= 0 {
            dup2(devnull, 0); dup2(devnull, 1); dup2(devnull, 2)
        }
        RunStore().prune(now: Date()) { pid in kill(pid, 0) == 0 || errno == EPERM }
        _exit(0)
    }
}

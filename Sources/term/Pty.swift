import Darwin
import Foundation

/// Original terminal attributes of stdin while it is in raw mode (nil when not raw).
nonisolated(unsafe) var savedTerminalAttributes: termios?

func restoreTerminal() {
    guard var saved = savedTerminalAttributes else { return }
    tcsetattr(0, TCSADRAIN, &saved)
    savedTerminalAttributes = nil
}

private func copyWindowSize(from source: Int32, to master: Int32) {
    var ws = winsize()
    if ioctl(source, TIOCGWINSZ, &ws) == 0 { _ = ioctl(master, TIOCSWINSZ, &ws) }
}

/// Runs the child on a pty (stdout is a terminal). Output goes to stdout and the log; stdin is proxied
/// when it is a terminal. The terminal is restored on every path out of this function.
/// Returns nil when the pty could not be set up (caller falls back to a plain exec).
func runPty(
    argv: [UnsafeMutablePointer<CChar>?], envp: [UnsafeMutablePointer<CChar>?],
    sigFD: Int32, recorder: Recorder
) -> Int32? {
    // Only touch the terminal (raw mode, reads) while we are its foreground process group. A job started
    // with `term cmd &` is not, and tcsetattr / read there would stop it with SIGTTOU / SIGTTIN.
    let stdinIsTTY = isatty(0) != 0 && tcgetpgrp(0) == getpgrp()
    let stdinIsBackgroundTTY = isatty(0) != 0 && !stdinIsTTY
    let stderrIsTTY = isatty(2) != 0

    var master: Int32 = -1
    var slave: Int32 = -1
    var slaveName = [CChar](repeating: 0, count: 256)
    let wsPointer = UnsafeMutablePointer<winsize>.allocate(capacity: 1)
    let attrPointer = UnsafeMutablePointer<termios>.allocate(capacity: 1)
    defer { wsPointer.deallocate(); attrPointer.deallocate() }
    wsPointer.initialize(to: winsize())
    attrPointer.initialize(to: termios())
    let haveSize = ioctl(1, TIOCGWINSZ, wsPointer) == 0
    let haveAttrs = stdinIsTTY && tcgetattr(0, attrPointer) == 0
    let attrs = attrPointer.pointee
    guard openpty(&master, &slave, &slaveName, haveAttrs ? attrPointer : nil, haveSize ? wsPointer : nil) == 0
    else { return nil }
    _ = fcntl(master, F_SETFD, FD_CLOEXEC)
    _ = fcntl(slave, F_SETFD, FD_CLOEXEC)

    // The new session leader opens the slave as fd 1 and so acquires it as its controlling terminal.
    let spawned = spawnChild(argv: argv, envp: envp, newSession: true) { actions in
        posix_spawn_file_actions_addopen(&actions, 1, slaveName, O_RDWR, 0)
        if stdinIsTTY {
            posix_spawn_file_actions_adddup2(&actions, 1, 0)
        } else if stdinIsBackgroundTTY {
            posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        }
        if stderrIsTTY { posix_spawn_file_actions_adddup2(&actions, 1, 2) }
    }
    close(slave)
    guard case .success(let pid) = spawned else {
        close(master)
        if case .failure(let err) = spawned { reportSpawnFailure(argv, err) }
        return spawnExitCode(spawned)
    }

    recorder.begin(childPid: pid)

    if stdinIsTTY, haveAttrs {
        savedTerminalAttributes = attrs
        var raw = attrs
        cfmakeraw(&raw)
        tcsetattr(0, TCSANOW, &raw)
    }
    defer { restoreTerminal(); close(master) }

    let buffer = UnsafeMutableRawPointer.allocate(byteCount: relayBufferSize, alignment: 16)
    var masterOpen = true
    var stdinOpen = stdinIsTTY
    var status: Int32?
    var deadline: Int64 = 0

    func reap() {
        guard status == nil else { return }
        var raw: Int32 = 0
        if waitpid(pid, &raw, WNOHANG) == pid {
            let code = exitCode(fromWaitStatus: raw)
            status = code
            recorder.childExited(code: code)
            deadline = monotonicMillis() + 100
        }
    }

    loop: while true {
        var pfds = [pollfd(fd: sigFD, events: Int16(POLLIN), revents: 0)]
        if masterOpen { pfds.append(pollfd(fd: master, events: Int16(POLLIN), revents: 0)) }
        if stdinOpen { pfds.append(pollfd(fd: 0, events: Int16(POLLIN), revents: 0)) }
        var timeout: Int32 = -1
        if status != nil {
            if !masterOpen { break loop }
            let remaining = deadline - monotonicMillis()
            if remaining <= 0 { break loop }
            timeout = Int32(remaining)
        }
        if poll(&pfds, nfds_t(pfds.count), timeout) < 0 {
            if errno == EINTR { continue }
            break loop
        }
        for p in pfds where p.revents != 0 {
            if p.fd == sigFD {
                for sig in drainSignals(sigFD) {
                    switch sig {
                    case SIGWINCH: copyWindowSize(from: 1, to: master)
                    case SIGINT, SIGTERM, SIGHUP: if status == nil { kill(-pid, sig) }
                    default: break
                    }
                }
                reap()
            } else if p.fd == master {
                let n = read(master, buffer, relayBufferSize)
                if n > 0 {
                    _ = writeAll(1, buffer, n)
                    recorder.append(buffer, n)
                } else if n == 0 || (errno != EINTR && errno != EAGAIN) {
                    masterOpen = false
                }
            } else if p.fd == 0 {
                if p.revents & Int16(POLLNVAL) != 0 { stdinOpen = false; continue }
                let n = read(0, buffer, relayBufferSize)
                if n > 0 {
                    _ = writeAll(master, buffer, n)
                } else if n == 0 || (errno != EINTR && errno != EAGAIN) {
                    stdinOpen = false
                }
            }
        }
        reap()
    }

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
    return status
}

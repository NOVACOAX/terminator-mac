import Darwin
import Foundation
import TerminatorKit

/// Environment knobs (also used by the tests).
enum AwakeEnv {
    static func string(_ name: String) -> String? {
        getenv(name).map { String(cString: $0) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    static var keeperInterval: TimeInterval {
        max(0.05, string("TERMINATOR_KEEPER_INTERVAL").flatMap(Double.init) ?? 15)
    }

    static var legacyPidfile: String { string("TERMINATOR_LEGACY_PIDFILE") ?? "/tmp/claude_caffeinate.pid" }

    static var claudePid: Int32? { string("TERMINATOR_CLAUDE_PID").flatMap { Int32($0) } }

    static var origin: String? {
        guard let entry = string("CLAUDE_CODE_ENTRYPOINT")?.lowercased() else { return nil }
        if entry.contains("vscode") { return "vscode" }
        if entry.contains("desktop") { return "desktop" }
        if entry.contains("cli") { return "cli" }
        return nil
    }
}

struct HookInput {
    var sessionId: String?
    var cwd: String?
}

/// Reads the hook JSON from stdin, giving up after one second so a hook can never hang Claude.
func readHookInput() -> HookInput {
    var input = HookInput(sessionId: AwakeEnv.string("CLAUDE_CODE_SESSION_ID"), cwd: nil)
    guard isatty(0) == 0 else { return input }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    let deadline = Date().addingTimeInterval(1)
    while data.count < 4 * 1024 * 1024 {
        let remaining = Int32(max(0, deadline.timeIntervalSinceNow * 1000))
        var pfd = pollfd(fd: 0, events: Int16(POLLIN), revents: 0)
        guard poll(&pfd, 1, remaining) > 0 else { break }
        let n = read(0, &buffer, buffer.count)
        if n <= 0 { break }
        data.append(buffer, count: n)
    }
    if let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
        if let id = object["session_id"] as? String, !id.isEmpty { input.sessionId = id }
        input.cwd = object["cwd"] as? String
    }
    return input
}

/// The old DIY hook kept one global caffeinate and its pid in a file. Take it over.
func killLegacyCaffeinate() {
    let path = AwakeEnv.legacyPidfile
    guard let text = try? String(contentsOfFile: path, encoding: .utf8),
          let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1,
          ProcessTree.executablePath(of: pid)?.split(separator: "/").last == "caffeinate" else { return }
    kill(pid, SIGTERM)
    try? FileManager.default.removeItem(atPath: path)
}

func isKeeperProcess(_ pid: Int32?) -> Bool {
    guard let pid, ProcessTree.isRunning(pid: pid) else { return false }
    return ProcessTree.executablePath(of: pid)?.split(separator: "/").last == "terminator-awake"
}

/// Starts `terminator-awake keeper --session <id>` in its own session with stdio on /dev/null,
/// so it outlives the hook. (`fork` is unavailable in Swift; `POSIX_SPAWN_SETSID` does the job.)
func spawnKeeper(sessionId: String) -> Int32? {
    let exe = ProcessTree.executablePath(of: getpid()) ?? CommandLine.arguments[0]
    var attr: posix_spawnattr_t?
    posix_spawnattr_init(&attr)
    defer { posix_spawnattr_destroy(&attr) }
    // POSIX_SPAWN_SETSID (0x400) | POSIX_SPAWN_CLOEXEC_DEFAULT (0x4000): nothing but stdio is inherited.
    posix_spawnattr_setflags(&attr, Int16(0x400 | 0x4000))
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)

    // Explicit types: older compilers (Swift 6.3) otherwise type the string literal as C pointers.
    let args: [String] = [exe, "keeper", "--session", sessionId]
    let argv: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) } + [nil]
    let envp: [UnsafeMutablePointer<CChar>?] =
        ProcessInfo.processInfo.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer {
        argv.forEach { free($0) }
        envp.forEach { free($0) }
    }
    var pid: pid_t = 0
    return posix_spawn(&pid, exe, &actions, &attr, argv, envp) == 0 ? pid : nil
}

/// Runs a hook subcommand. Never throws and never reports failure: a broken keep-awake hook must
/// not disturb Claude.
func runHook(_ sub: String) {
    if sub == "prompt" { killLegacyCaffeinate() }
    let input = readHookInput()
    guard let id = input.sessionId else { return }
    let store = SleepStateStore()
    let now = Date()
    do {
        switch sub {
        case "prompt":
            let claudePid = AwakeEnv.claudePid ?? ProcessTree.nearestClaude(of: getpid()) ?? 0
            let cwd = input.cwd ?? FileManager.default.currentDirectoryPath
            try store.mutate(id) { state in
                var s = state ?? SleepSessionState(
                    sessionId: id, cwd: cwd, claudePid: claudePid, startedAt: now, lastActivity: now,
                    turnActive: true, origin: AwakeEnv.origin)
                s.turnActive = true
                s.lastActivity = now
                s.cwd = cwd
                if claudePid > 0 { s.claudePid = claudePid }
                if let origin = AwakeEnv.origin { s.origin = origin }
                if !isKeeperProcess(s.keeperPid) {
                    s.caffeinatePid = nil
                    s.keeperPid = spawnKeeper(sessionId: id)
                }
                state = s
            }
        case "activity":
            try store.mutate(id) { $0?.lastActivity = now }
        case "stop":
            try store.mutate(id) { $0?.turnActive = false }
        case "end":
            var keeper: Int32?
            try store.mutate(id) { state in
                keeper = state?.keeperPid
                state = nil
            }
            if isKeeperProcess(keeper), let keeper { kill(keeper, SIGTERM) }
        default:
            break
        }
    } catch {
        // Swallowed on purpose.
    }
}

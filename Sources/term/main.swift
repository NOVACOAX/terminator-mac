import Darwin
import Foundation
import TerminatorKit

// MARK: - Spawning

enum SpawnResult {
    case success(pid_t)
    case failure(Int32)
}

func spawnChild(
    argv: [UnsafeMutablePointer<CChar>?], envp: [UnsafeMutablePointer<CChar>?], newSession: Bool = false,
    actions configure: (inout posix_spawn_file_actions_t?) -> Void
) -> SpawnResult {
    var actions: posix_spawn_file_actions_t?
    var attr: posix_spawnattr_t?
    posix_spawn_file_actions_init(&actions)
    posix_spawnattr_init(&attr)
    defer {
        posix_spawn_file_actions_destroy(&actions)
        posix_spawnattr_destroy(&attr)
    }
    var flags: Int32 = 0
    if newSession { flags |= 0x0400 /* POSIX_SPAWN_SETSID */ }
    posix_spawnattr_setflags(&attr, Int16(flags))
    configure(&actions)

    var pid: pid_t = 0
    let err = posix_spawnp(&pid, argv[0]!, &actions, &attr, argv, envp)
    return err == 0 ? .success(pid) : .failure(err)
}

func reportSpawnFailure(_ argv: [UnsafeMutablePointer<CChar>?], _ err: Int32) {
    let name = argv[0].map { String(cString: $0) } ?? "?"
    fputs("term: \(name): \(String(cString: strerror(err)))\n", stderr)
}

func spawnExitCode(_ result: SpawnResult) -> Int32 {
    if case .failure(let err) = result { return err == EACCES ? 126 : 127 }
    return 0
}

func execOrExit(_ argv: [UnsafeMutablePointer<CChar>?]) -> Never {
    execvp(argv[0]!, argv)
    reportSpawnFailure(argv, errno)
    exit(errno == EACCES ? 126 : 127)
}

@_silgen_name("_NSGetEnviron") func nsGetEnviron() -> UnsafeMutablePointer<UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?>

/// Raw environ pointers (byte-exact), without any previous TERMINATOR_RUN_ID, plus the new one.
func childEnvironment(runID: String) -> [UnsafeMutablePointer<CChar>?] {
    var result: [UnsafeMutablePointer<CChar>?] = []
    let key = "TERMINATOR_RUN_ID="
    var cursor = nsGetEnviron().pointee
    while let entry = cursor?.pointee {
        if strncmp(entry, key, key.utf8.count) != 0 { result.append(entry) }
        cursor = cursor.map { $0 + 1 }
    }
    result.append(strdup(key + runID))
    result.append(nil)
    return result
}

func makeRunID() -> String {
    let millis = Int64(Date().timeIntervalSince1970 * 1000)
    return "\(millis)-" + String(format: "%06x", UInt32.random(in: 0..<0x100_0000))
}

/// Claude's Bash tool wraps the user's command as `... eval '<cmd>' < /dev/null && pwd -P >| <file>`.
func classify(script: String) -> RunKind? {
    if script.contains("eval '") && script.contains("pwd -P >| ") { return .bashTool }
    if !script.contains("eval ") && !script.contains("pwd -P >|") { return .other }
    return nil
}

func currentDirectory() -> String {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    return getcwd(&buffer, buffer.count) != nil ? String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) : ""
}

/// True when fds 1 and 2 refer to the same file (same device and inode, inode known).
func standardStreamsShareFile() -> Bool {
    var a = stat(), b = stat()
    guard fstat(1, &a) == 0, fstat(2, &b) == 0 else { return false }
    return a.st_ino != 0 && a.st_dev == b.st_dev && a.st_ino == b.st_ino
}

func nearestClaudePid() -> Int32? { ProcessTree.nearestClaude(of: getpid()) }

// MARK: - Entry

let rawArgs: [UnsafeMutablePointer<CChar>?] = (1..<Int(CommandLine.argc)).map { CommandLine.unsafeArgv[$0] }
let args = rawArgs.map { String(cString: $0!) }

var argv: [UnsafeMutablePointer<CChar>?]
var claudeScript: String?

/// Started as `term-claude` (a link to `term`), it is the Claude prefix without a flag. Claude Code launches
/// MCP servers as `spawn(prefix, [script])`, taking the whole prefix as the program, so the prefix it is given
/// must be a bare path: `term-claude <script>` means `term --claude-prefix <script>`.
let invokedAsPrefix = CommandLine.arguments.first.map { ($0 as NSString).lastPathComponent == "term-claude" } ?? false
let prefixArgs = invokedAsPrefix ? Array(args) : (args.first == "--claude-prefix" ? Array(args.dropFirst()) : nil)

if let prefixArgs {
    guard prefixArgs.count == 1 else {
        fputs("usage: term --claude-prefix <shell-script-string>\n       term-claude <shell-script-string>\n", stderr)
        exit(2)
    }
    let script = prefixArgs[0]
    let scriptArg = rawArgs[invokedAsPrefix ? 0 : 1]
    func nonEmptyEnv(_ name: String) -> String? {
        getenv(name).map { String(cString: $0) }.flatMap { $0.isEmpty ? nil : $0 }
    }
    let shell = ShellChoice.resolve(
        script: script, claudeCodeShell: nonEmptyEnv("CLAUDE_CODE_SHELL"), shell: nonEmptyEnv("SHELL"))
    // Claude itself runs `<shell> -c -l '<prefix> <script>'`, so the script it meant to run sees a login shell.
    argv = [strdup(shell), strdup("-c"), strdup("-l"), scriptArg, nil]
    claudeScript = script
} else if args.isEmpty {
    fputs("usage: term <command> [args...]\n       term --claude-prefix <shell-script-string>\n", stderr)
    exit(2)
} else {
    argv = rawArgs + [nil]
}

// Nested term, or one of our own hook commands: run it untouched.
let nested = getenv("TERMINATOR_RUN_ID").map { $0.pointee != 0 } ?? false
if nested || args.contains(where: { $0.contains("terminator-awake") }) {
    execOrExit(argv)
}

signal(SIGPIPE, SIG_DFL)
let sigFD = installSignalHandlers([SIGCHLD, SIGINT, SIGTERM, SIGHUP, SIGWINCH, SIGPIPE])
if sigFD < 0 { execOrExit(argv) }

let runID = makeRunID()
let envp = childEnvironment(runID: runID)
let recorder = Recorder(record: RunRecord(
    id: runID,
    command: claudeScript.map { [$0] } ?? args,
    cwd: currentDirectory(),
    termPid: getpid(),
    startedAt: Date(),
    source: claudeScript == nil ? .user : .claude,
    sessionId: claudeScript == nil ? nil : getenv("CLAUDE_CODE_SESSION_ID").map { String(cString: $0) },
    claudePid: claudeScript == nil ? nil : nearestClaudePid(),
    kind: claudeScript.flatMap(classify)
))

var status: Int32 = 1
if isatty(1) != 0 {
    guard let s = runPty(argv: argv, envp: envp, sigFD: sigFD, recorder: recorder) else { execOrExit(argv) }
    status = s
} else {
    // When fds 1 and 2 are the same open file (Claude's Bash tool), the child gets ONE pipe on both, so the
    // order in which it wrote stdout and stderr survives. Otherwise each stream keeps its own pipe.
    let shared = standardStreamsShareFile()
    var outPipe: [Int32] = [0, 0]
    var errPipe: [Int32] = [-1, -1]
    guard pipe(&outPipe) == 0, shared || pipe(&errPipe) == 0 else { execOrExit(argv) }
    for fd in outPipe + errPipe where fd >= 0 { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }

    // The child stays in term's own process group (like the command would without term), so a group kill
    // aimed at term (Claude's timeout/cancel) reaches it too.
    let spawned = spawnChild(argv: argv, envp: envp) { actions in
        posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
        posix_spawn_file_actions_adddup2(&actions, shared ? outPipe[1] : errPipe[1], 2)
    }
    close(outPipe[1])
    if errPipe[1] >= 0 { close(errPipe[1]) }
    switch spawned {
    case .failure(let err):
        reportSpawnFailure(argv, err)
        exit(spawnExitCode(spawned))
    case .success(let pid):
        recorder.begin(childPid: pid)
        var streams = [PipeStream(readFD: outPipe[0], destination: 1)]
        if !shared { streams.append(PipeStream(readFD: errPipe[0], destination: 2)) }
        status = relayPipes(
            pid: pid, streams: streams, sigFD: sigFD, target: SignalTarget(pid: pid), recorder: recorder)
    }
}

recorder.closeLog()
if recorder.active { pruneIfDue() }
exit(status)

import Foundation
import Testing
import TerminatorKit

struct TermResult {
    var status: Int32
    var stdout: Data
    var stderr: Data
    var seconds: Double
    var out: String { String(decoding: stdout, as: UTF8.self) }
    var err: String { String(decoding: stderr, as: UTF8.self) }
}

/// Runs `.build/debug/term` with stdout/stderr captured to files (so any output size is safe).
func runTerm(
    _ args: [String], home: URL, env: [String: String] = [:], stdin: Data? = nil, executable: URL? = nil
) throws -> TermResult {
    let scratch = FileManager.default.temporaryDirectory
        .appending(path: "term-io-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let outURL = scratch.appending(path: "out"), errURL = scratch.appending(path: "err")
    FileManager.default.createFile(atPath: outURL.path, contents: nil)
    FileManager.default.createFile(atPath: errURL.path, contents: nil)

    let p = Process()
    p.executableURL = executable ?? CLIPaths.binary("term")
    p.arguments = args
    var environment = ProcessInfo.processInfo.environment
    environment["TERMINATOR_RUN_ID"] = nil
    environment["TERMINATOR_HOME"] = home.path
    environment["CLAUDE_CODE_SHELL"] = "/bin/sh"
    for (k, v) in env { environment[k] = v }
    p.environment = environment
    p.standardOutput = try FileHandle(forWritingTo: outURL)
    p.standardError = try FileHandle(forWritingTo: errURL)
    let input = Pipe()
    p.standardInput = input
    let start = Date()
    try p.run()
    if let stdin { input.fileHandleForWriting.write(stdin) }
    try? input.fileHandleForWriting.close()
    p.waitUntilExit()
    return TermResult(
        status: p.terminationStatus, stdout: try Data(contentsOf: outURL), stderr: try Data(contentsOf: errURL),
        seconds: Date().timeIntervalSince(start))
}

func withHome<T>(_ body: (URL) throws -> T) throws -> T {
    let base = FileManager.default.temporaryDirectory
        .appending(path: "term-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    let home = base.appending(path: "home", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    return try body(home)
}

func runs(in home: URL) -> [RunRecord] {
    RunStore(root: home.appending(path: "runs", directoryHint: .isDirectory)).list()
}

func logData(in home: URL, _ r: RunRecord) -> Data {
    let store = RunStore(root: home.appending(path: "runs", directoryHint: .isDirectory))
    return (try? Data(contentsOf: store.outputURL(id: r.id))) ?? Data()
}

@Suite(.serialized) struct TermTests {
    @Test func exitCodeAndOutputPassThrough() throws {
        try withHome { home in
            let r = try runTerm(["sh", "-c", "printf 'hi\\n'; printf err >&2; exit 3"], home: home)
            #expect(r.out == "hi\n")
            #expect(r.err == "err")
            #expect(r.status == 3)
            let recorded = try #require(runs(in: home).first)
            #expect(recorded.exitCode == 3)
            #expect(recorded.endedAt != nil)
            #expect(recorded.source == .user)
            #expect(recorded.kind == nil)
            let log = String(decoding: logData(in: home, recorded), as: UTF8.self)
            #expect(log.contains("hi"))
            #expect(log.contains("err"))
        }
    }

    @Test func signalExitIs128PlusSignal() throws {
        try withHome { home in
            let r = try runTerm(["sh", "-c", "kill -TERM $$"], home: home)
            #expect(r.status == 143)
            #expect(runs(in: home).first?.exitCode == 143)
        }
    }

    @Test func stdinPassesThrough() throws {
        try withHome { home in
            let r = try runTerm(["cat"], home: home, stdin: Data("abc\n".utf8))
            #expect(r.out == "abc\n")
            #expect(r.status == 0)
        }
    }

    @Test func pipeModeHugeBinaryOutputIsIdenticalAndLogCapped() throws {
        try withHome { home in
            var fixture = Data(count: 20_000_000)
            var state: UInt64 = 0x9E37_79B9_7F4A_7C15
            fixture.withUnsafeMutableBytes { raw in
                for i in 0..<raw.count / 8 {
                    state &+= 0x9E37_79B9_7F4A_7C15
                    var z = state
                    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                    raw.storeBytes(of: z ^ (z >> 31), toByteOffset: i * 8, as: UInt64.self)
                }
            }
            try FileManager.default.createDirectory(at: home.deletingLastPathComponent(), withIntermediateDirectories: true)
            let file = home.deletingLastPathComponent().appending(path: "fixture.bin")
            try fixture.write(to: file)

            let plainStart = Date()
            let plain = try runTerm(["cat", file.path], home: home.deletingLastPathComponent().appending(path: "nohome"),
                                    env: ["TERMINATOR_RUN_ID": "x"])
            _ = plain
            let plainSeconds = Date().timeIntervalSince(plainStart)

            let r = try runTerm(["cat", file.path], home: home)
            #expect(r.stdout == fixture)
            #expect(r.status == 0)
            let recorded = try #require(runs(in: home).last)
            #expect(recorded.truncated)
            let size = logData(in: home, recorded).count
            #expect(size <= 5 * 1024 * 1024 + 1024)
            #expect(r.seconds < max(plainSeconds * 1.5, 0.3))
        }
    }

    @Test func lingeringGrandchildKeepsWritingAfterTermExits() throws {
        try withHome { home in
            let pipe = Pipe()
            let p = Process()
            p.executableURL = CLIPaths.binary("term")
            p.arguments = ["sh", "-c", "(sleep 0.5; echo late) & echo early"]
            var environment = ProcessInfo.processInfo.environment
            environment["TERMINATOR_RUN_ID"] = nil
            environment["TERMINATOR_HOME"] = home.path
            p.environment = environment
            p.standardOutput = pipe
            let start = Date()
            try p.run()
            p.waitUntilExit()
            let elapsed = Date().timeIntervalSince(start)
            #expect(p.terminationStatus == 0)
            #expect(elapsed < 0.3)
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            #expect(String(decoding: data, as: UTF8.self) == "early\nlate\n")
            #expect(runs(in: home).first?.exitCode == 0)
        }
    }

    @Test func nestedTermDoesNotRecordTwice() throws {
        try withHome { home in
            let term = CLIPaths.binary("term").path
            let r = try runTerm([term, "true"], home: home)
            #expect(r.status == 0)
            #expect(runs(in: home).count == 1)
        }
    }

    @Test func awakeHookCommandsAreNotRecorded() throws {
        try withHome { home in
            let r = try runTerm(["sh", "-c", "true # terminator-awake"], home: home)
            #expect(r.status == 0)
            #expect(runs(in: home).isEmpty)
        }
    }

    @Test func claudePrefixNestedRunIsNotRecorded() throws {
        try withHome { home in
            let nested = try runTerm(["--claude-prefix", "echo hi"], home: home, env: ["TERMINATOR_RUN_ID": "x"])
            #expect(nested.out == "hi\n")
            #expect(runs(in: home).isEmpty)
            let awake = try runTerm(["--claude-prefix", "echo hi # terminator-awake"], home: home)
            #expect(awake.out == "hi\n")
            #expect(awake.status == 0)
            #expect(runs(in: home).isEmpty)
        }
    }

    @Test func unwritableHomeStillRunsCommand() throws {
        let r = try runTerm(["echo", "ok"], home: URL(fileURLWithPath: "/dev/null/x"))
        #expect(r.out == "ok\n")
        #expect(r.status == 0)
        #expect(r.err.isEmpty)
    }

    @Test func termClaudeAliasIsThePrefixWithoutAFlag() throws {
        try withHome { home in
            // Claude spawns MCP servers as `spawn(prefix, [script])` and runs Bash as `'prefix' 'script'`.
            let dir = home.deletingLastPathComponent().appending(path: "with space", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let alias = dir.appending(path: "term-claude")
            try FileManager.default.createSymbolicLink(atPath: alias.path, withDestinationPath: CLIPaths.binary("term").path)
            let r = try runTerm(["echo hi; exit 4"], home: home, env: ["CLAUDE_CODE_SESSION_ID": "s2"], executable: alias)
            #expect(r.out == "hi\n")
            #expect(r.status == 4)
            let recorded = try #require(runs(in: home).first)
            #expect(recorded.source == .claude)
            #expect(recorded.sessionId == "s2")
            // stdin reaches the command (MCP servers talk over it).
            let echo = try runTerm(["cat"], home: home, stdin: Data("ping\n".utf8), executable: alias)
            #expect(echo.out == "ping\n")
            #expect(try runTerm([], home: home, executable: alias).status == 2)
        }
    }

    @Test func claudePrefixRecordsSession() throws {
        try withHome { home in
            let r = try runTerm(["--claude-prefix", "echo hi"], home: home, env: ["CLAUDE_CODE_SESSION_ID": "s1"])
            #expect(r.out == "hi\n")
            let recorded = try #require(runs(in: home).first)
            #expect(recorded.source == .claude)
            #expect(recorded.sessionId == "s1")
            #expect(recorded.command == ["echo hi"])
        }
    }

    @Test func claudePrefixSetsKind() throws {
        try withHome { home in
            func kind(of script: String?) throws -> RunKind? {
                for r in runs(in: home) { RunStore(root: home.appending(path: "runs")).remove(id: r.id) }
                _ = try runTerm(script.map { ["--claude-prefix", $0] } ?? ["true"], home: home)
                return try #require(runs(in: home).first).kind
            }
            let bash = "source /x/shell-snapshots/s.sh && eval 'echo hi' < /dev/null && pwd -P >| /tmp/c"
            let bashKind = try kind(of: bash)
            let hookKind = try kind(of: "echo hook")
            let evalKind = try kind(of: "eval foo")
            let plainKind = try kind(of: nil)
            #expect(bashKind == .bashTool)
            #expect(hookKind == .other)
            #expect(evalKind == nil)
            #expect(plainKind == nil)
        }
    }

    @Test func claudePrefixRunsOneStringAsShellScript() throws {
        try withHome { home in
            let r = try runTerm(["--claude-prefix", "false || echo x; exit 3"], home: home)
            #expect(r.out == "x\n")
            #expect(r.status == 3)
        }
    }

    @Test func overheadIsSmall() throws {
        try withHome { home in
            func median(_ run: () throws -> Double) rethrows -> Double {
                var samples = try (0..<20).map { _ in try run() }
                samples.sort()
                return (samples[9] + samples[10]) / 2
            }
            func time(_ exe: String, _ args: [String]) throws -> Double {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: exe)
                p.arguments = args
                var environment = ProcessInfo.processInfo.environment
                environment["TERMINATOR_RUN_ID"] = nil
                environment["TERMINATOR_HOME"] = home.path
                p.environment = environment
                p.standardOutput = FileHandle.nullDevice
                let start = Date()
                try p.run()
                p.waitUntilExit()
                return Date().timeIntervalSince(start) * 1000
            }
            let base = try median { try time("/usr/bin/true", []) }
            let wrapped = try median { try time(CLIPaths.binary("term").path, ["true"]) }
            // Process spawns are several times slower on shared CI VMs (GitHub sets CI=true), so the
            // budget there only catches real regressions; on a Mac the 15 ms budget applies.
            let budget = ProcessInfo.processInfo.environment["CI"] == nil ? 15.0 : 40.0
            #expect(wrapped - base < budget, "term added \(wrapped - base) ms (budget \(budget) ms)")
        }
    }

    @Test func ptyModeGivesChildATerminal() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        p.arguments = ["-q", "/dev/null", CLIPaths.binary("term").path, "sh", "-c", "test -t 1 && echo tty"]
        var environment = ProcessInfo.processInfo.environment
        environment["TERMINATOR_RUN_ID"] = nil
        environment["TERMINATOR_HOME"] = FileManager.default.temporaryDirectory
            .appending(path: "term-pty-\(UUID().uuidString)").path
        p.environment = environment
        let out = Pipe()
        p.standardOutput = out
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        try? FileManager.default.removeItem(atPath: environment["TERMINATOR_HOME"]!)
        #expect(String(decoding: data, as: UTF8.self).contains("tty"))
    }

    // MARK: - Final-review regressions

    /// Claude hands the Bash tool ONE file for both stdout and stderr; ordering must survive the relay.
    @Test func sharedStdoutStderrFileKeepsExactInterleaving() throws {
        try withHome { home in
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            let file = home.appending(path: "both.out")
            FileManager.default.createFile(atPath: file.path, contents: nil)
            let handle = try FileHandle(forWritingTo: file)
            let p = Process()
            p.executableURL = CLIPaths.binary("term")
            p.arguments = ["sh", "-c", "i=0; while [ $i -lt 300 ]; do echo o$i; echo e$i >&2; i=$((i+1)); done"]
            var environment = ProcessInfo.processInfo.environment
            environment["TERMINATOR_RUN_ID"] = nil
            environment["TERMINATOR_HOME"] = home.path
            p.environment = environment
            p.standardOutput = handle
            p.standardError = handle   // same open file for fds 1 and 2
            p.standardInput = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            try handle.close()
            let expected = (0..<300).map { "o\($0)\ne\($0)\n" }.joined()
            #expect(String(decoding: try Data(contentsOf: file), as: UTF8.self) == expected)
        }
    }

    @Test func claudePrefixWorksWhenShellVariableIsUnusable() throws {
        try withHome { home in
            let r = try runTerm(
                ["--claude-prefix", "echo hi"], home: home,
                env: ["CLAUDE_CODE_SHELL": "", "SHELL": "/usr/bin/false", "ZDOTDIR": home.path])
            #expect(r.out == "hi\n")
            #expect(r.status == 0)
        }
    }

    /// Claude kills a Bash command by process group; the wrapped child must be in term's group.
    @Test func groupKillLeavesNoSurvivor() throws {
        try withHome { home in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", "set -m; \"$0\" sleep 30 & echo $!; wait"]
            // $0 is passed through the argument list so paths with spaces work.
            p.arguments?.append(CLIPaths.binary("term").path)
            var environment = ProcessInfo.processInfo.environment
            environment["TERMINATOR_RUN_ID"] = nil
            environment["TERMINATOR_HOME"] = home.path
            p.environment = environment
            let out = Pipe()
            p.standardOutput = out
            p.standardInput = FileHandle.nullDevice
            try p.run()
            let line = String(decoding: out.fileHandleForReading.availableData, as: UTF8.self)
            let termPid = try #require(Int32(line.trimmingCharacters(in: .whitespacesAndNewlines)))
            #expect(getpgid(termPid) == termPid)   // job control made term its own group leader

            var sleeper: Int32 = 0
            for _ in 0..<50 where sleeper == 0 {
                let pg = Process()
                pg.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
                pg.arguments = ["-P", String(termPid)]
                let o = Pipe()
                pg.standardOutput = o
                try pg.run()
                let text = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                pg.waitUntilExit()
                sleeper = Int32(text.split(separator: "\n").first ?? "") ?? 0
                if sleeper == 0 { usleep(100_000) }
            }
            let child = try #require(sleeper != 0 ? sleeper : nil)
            defer { kill(child, SIGKILL) }
            #expect(getpgid(child) == termPid)

            kill(-termPid, SIGKILL)
            p.waitUntilExit()
            var alive = true
            for _ in 0..<50 where alive {
                alive = kill(child, 0) == 0
                if alive { usleep(100_000) }
            }
            #expect(!alive)
        }
    }

    /// `term cmd &` from an interactive shell must not be stopped by SIGTTOU/SIGTTIN.
    @Test func backgroundedPtyRunIsNotStopped() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "term-bg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        p.arguments = ["-q", "/dev/null", "/bin/sh", "-c",
                       "set -m; \"$0\" sh -c 'echo child-ran' & wait $!; echo rc=$?", CLIPaths.binary("term").path]
        var environment = ProcessInfo.processInfo.environment
        environment["TERMINATOR_RUN_ID"] = nil
        environment["TERMINATOR_HOME"] = home.path
        p.environment = environment
        let out = Pipe()
        p.standardOutput = out
        p.standardInput = FileHandle.nullDevice
        try p.run()
        // Without the fix the backgrounded term is stopped and script never finishes.
        let scriptPid = p.processIdentifier
        let watchdog = DispatchWorkItem { kill(scriptPid, SIGKILL) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: watchdog)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        watchdog.cancel()
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("child-ran"))
        #expect(text.contains("rc=0"))
    }
}

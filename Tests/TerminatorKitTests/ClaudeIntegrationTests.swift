import Foundation
import Testing
@testable import TerminatorKit

private struct Sandbox {
    let dir: URL
    let settings: URL
    let integration: ClaudeIntegration
    let binDir = URL(fileURLWithPath: "/Users/someone/.local/bin", isDirectory: true)

    init(dir: URL, fixture: String? = "claude-settings-realistic") throws {
        self.dir = dir
        settings = dir.appending(path: "claude/settings.json")
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let fixture {
            let src = try #require(Bundle.module.url(forResource: fixture, withExtension: "json", subdirectory: "Fixtures"))
            try FileManager.default.copyItem(at: src, to: settings)
        }
        integration = ClaudeIntegration(
            settingsURL: settings, binDir: binDir, stateURL: dir.appending(path: "state/claude-integration.json"),
            isExecutable: { _ in true })
    }

    var text: String { (try? String(contentsOf: settings, encoding: .utf8)) ?? "" }
    var root: JSONValue { get throws { try JSONValue.parse(Data(contentsOf: settings)) } }

    func commands(_ event: String) throws -> [[String]] {
        try (root["hooks"]?[event]?.arrayElements ?? []).map { group in
            (group["hooks"]?.arrayElements ?? []).compactMap { $0["command"]?.stringValue }
        }
    }

    func backups() -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: settings.deletingLastPathComponent().path)) ?? []
        return names.filter { $0.contains(".terminator-backup-") }.map { settings.deletingLastPathComponent().appending(path: $0) }
    }
}

@Suite struct ClaudeIntegrationTests {
    @Test func statusFindsCaffeinateHooks() throws {
        try withTempDir { dir in
            let sb = try Sandbox(dir: dir)
            let status = sb.integration.status()
            #expect(status.termPrefix == .off)
            #expect(status.keepAwake == .off)
            #expect(status.caffeinateHooks.map(\.event) == ["UserPromptSubmit", "Stop"])
            #expect(status.caffeinateHooks[0].command.contains("caffeinate -dimsu"))
        }
    }

    @Test func statusFindsCaffeinateInScriptFile() throws {
        try withTempDir { dir in
            let script = dir.appending(path: "keep-it-up.sh")
            try "#!/bin/sh\nexec /usr/bin/caffeinate -i -w $PPID\n".write(to: script, atomically: true, encoding: .utf8)
            let settings = dir.appending(path: "settings.json")
            let json = #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"\#(script.path)"}]}]}}"#
            try json.write(to: settings, atomically: true, encoding: .utf8)
            let i = ClaudeIntegration(
                settingsURL: settings, binDir: dir, stateURL: dir.appending(path: "s.json"), isExecutable: { _ in true })
            #expect(i.status().caffeinateHooks.map(\.event) == ["Stop"])
        }
    }

    @Test func keepAwakeInstallAppendsAfterExistingHooks() throws {
        try withTempDir { dir in
            let sb = try Sandbox(dir: dir)
            let before = try sb.root
            try sb.integration.apply(.init(enableKeepAwake: true))
            let bin = "/Users/someone/.local/bin/terminator-awake"

            let pre = try sb.commands("PreToolUse")
            #expect(pre.count == 3)
            #expect(pre[0] == ["/Users/someone/.claude/hooks/rtk-rewrite.sh"])
            #expect(pre[2] == ["\(bin) activity"])
            #expect(try sb.commands("PostToolUse") == [["\(bin) activity"]])
            #expect(try sb.commands("UserPromptSubmit").last == ["\(bin) prompt"])
            #expect(try sb.commands("Stop").last == ["\(bin) stop"])
            #expect(try sb.commands("SessionEnd") == [["\(bin) end"]])
            let matcher = try sb.root["hooks"]?["PreToolUse"]?.arrayElements?[2]["matcher"]?.stringValue
            #expect(matcher == "*")
            // Everything else is untouched, in order.
            #expect(try sb.root["env"] == before["env"])
            #expect(try sb.root.objectPairs?.map(\.0) == before.objectPairs?.map(\.0))
            #expect(sb.integration.status().keepAwake == .on)
            #expect(sb.integration.status().caffeinateHooks.count == 2)  // still there
        }
    }

    @Test func replaceCaffeinateHooksRemovesThemAndUninstallRestoresPositions() throws {
        try withTempDir { dir in
            let sb = try Sandbox(dir: dir)
            let original = sb.text
            try sb.integration.apply(.init(enableKeepAwake: true, replaceCaffeinateHooks: true))
            #expect(sb.integration.status().caffeinateHooks.isEmpty)
            #expect(sb.integration.status().keepAwake == .on)
            #expect(try sb.commands("Stop").count == 2)  // notify-done + ours
            #expect(try sb.commands("UserPromptSubmit")[0] == ["/Users/someone/.claude/hooks/log-prompt.sh"])
            // Scripts on disk are never touched; only settings.json changed.
            try sb.integration.apply(.init(enableKeepAwake: false))
            #expect(sb.text == original)
            #expect(sb.integration.status().caffeinateHooks.count == 2)
            #expect(sb.integration.status().keepAwake == .off)
        }
    }

    @Test func uninstallRestoresEventsThatWereEmptiedAndRecreated() throws {
        try withTempDir { dir in
            let sb = try Sandbox(dir: dir, fixture: nil)
            let json = """
            {
              "a": 1,
              "hooks": {
                "Stop": [
                  {
                    "hooks": [
                      {
                        "type": "command",
                        "command": "caffeinate -i"
                      },
                      {
                        "type": "command",
                        "command": "caffeinate -d"
                      }
                    ]
                  }
                ],
                "Notification": []
              },
              "z": 2
            }

            """
            try json.write(to: sb.settings, atomically: true, encoding: .utf8)
            try sb.integration.apply(.init(enableTerm: true, enableKeepAwake: true, replaceCaffeinateHooks: true))
            try sb.integration.apply(.init(enableTerm: false, enableKeepAwake: false))
            #expect(sb.text == json)
        }
    }

    @Test func termInstallSetsAbsolutePrefix() throws {
        try withTempDir { dir in
            let sb = try Sandbox(dir: dir)
            let original = sb.text
            try sb.integration.apply(.init(enableTerm: true))
            #expect(try sb.root["env"]?["CLAUDE_CODE_SHELL_PREFIX"]?.stringValue
                == "/Users/someone/.local/bin/term-claude")
            #expect(sb.integration.status().termPrefix == .on)
            // Added after the existing env keys.
            #expect(try sb.root["env"]?.objectPairs?.last?.0 == "CLAUDE_CODE_SHELL_PREFIX")
            try sb.integration.apply(.init(enableTerm: false))
            #expect(sb.text == original)
        }
    }

    @Test func existingPrefixIsLeftAloneAndReported() throws {
        try withTempDir { dir in
            let sb = try Sandbox(dir: dir, fixture: "claude-settings-prefix")
            let original = sb.text
            #expect(sb.integration.status().termPrefix == .conflict(existing: "/Users/someone/bin/other-wrapper"))
            #expect(throws: ClaudeIntegrationError.prefixConflict(existing: "/Users/someone/bin/other-wrapper")) {
                try sb.integration.apply(.init(enableTerm: true, enableKeepAwake: true))
            }
            #expect(sb.text == original)  // nothing was half-applied
            #expect(sb.backups().isEmpty)
            try sb.integration.apply(.init(enableTerm: false))  // not ours: untouched
            #expect(sb.text == original)
        }
    }

    @Test func installIsIdempotent() throws {
        try withTempDir { dir in
            let sb = try Sandbox(dir: dir)
            let change = ClaudeIntegration.Change(enableTerm: true, enableKeepAwake: true, replaceCaffeinateHooks: true)
            try sb.integration.apply(change)
            let once = sb.text
            let backupsAfterFirst = sb.backups().count
            let second = try sb.integration.apply(change)
            #expect(sb.text == once)
            #expect(second == sb.settings)  // no-op: nothing written, no new backup
            #expect(sb.backups().count == backupsAfterFirst)
            let p = try sb.integration.preview(change)
            #expect(p.before == p.after)
            try sb.integration.apply(.init(enableTerm: false, enableKeepAwake: false))
            let restored = try sb.root
            #expect(try JSONValue.parse(Data(sb.text.utf8)) == restored)
        }
    }

    @Test func installOnMissingSettingsCreatesMinimalFile() throws {
        try withTempDir { dir in
            let sb = try Sandbox(dir: dir, fixture: nil)
            #expect(sb.integration.status().termPrefix == .off)
            try sb.integration.apply(.init(enableTerm: true))
            #expect(sb.text == "{\n  \"env\": {\n    \"CLAUDE_CODE_SHELL_PREFIX\": \"/Users/someone/.local/bin/term-claude\"\n  }\n}\n")
            try sb.integration.apply(.init(enableKeepAwake: true))
            #expect(sb.integration.status().keepAwake == .on)
            try sb.integration.apply(.init(enableTerm: false, enableKeepAwake: false))
            #expect(try sb.root == .object([]))
        }
    }

    @Test func everyWriteMakesABackup() throws {
        try withTempDir { dir in
            let sb = try Sandbox(dir: dir)
            let original = sb.text
            let backup = try sb.integration.apply(.init(enableTerm: true))
            #expect(try String(contentsOf: backup, encoding: .utf8) == original)
            let afterTerm = sb.text
            let second = try sb.integration.apply(.init(enableKeepAwake: true))
            #expect(second != backup)
            #expect(try String(contentsOf: second, encoding: .utf8) == afterTerm)
            #expect(sb.backups().count == 2)
        }
    }

    @Test func previewDoesNotWrite() throws {
        try withTempDir { dir in
            let sb = try Sandbox(dir: dir)
            let original = sb.text
            let p = try sb.integration.preview(.init(enableTerm: true, enableKeepAwake: true))
            #expect(p.before == original)
            #expect(p.after.contains("terminator-awake prompt"))
            #expect(sb.text == original)
            #expect(sb.backups().isEmpty)
            #expect(!FileManager.default.fileExists(atPath: dir.appending(path: "state").path))
        }
    }

    @Test func hookCommandWithSpacesInBinDirIsQuoted() throws {
        try withTempDir { dir in
            let bin = dir.appending(path: "my bin", directoryHint: .isDirectory)
            let settings = dir.appending(path: "settings.json")
            let i = ClaudeIntegration(
                settingsURL: settings, binDir: bin, stateURL: dir.appending(path: "s.json"), isExecutable: { _ in true })
            try i.apply(.init(enableTerm: true, enableKeepAwake: true))
            let root = try JSONValue.parse(Data(contentsOf: settings))
            let cmd = root["hooks"]?["Stop"]?.arrayElements?[0]["hooks"]?.arrayElements?[0]["command"]?.stringValue
            #expect(cmd == "'\(bin.path)/terminator-awake' stop")
            #expect(root["env"]?["CLAUDE_CODE_SHELL_PREFIX"]?.stringValue == "\(bin.path)/term-claude")
            #expect(i.status().keepAwake == .on)
        }
    }

    @Test func refusesToEnableWhenBinariesAreMissing() throws {
        try withTempDir { dir in
            let bin = dir.appending(path: "bin", directoryHint: .isDirectory)
            let settings = dir.appending(path: "settings.json")
            try Data("{}\n".utf8).write(to: settings)
            let i = ClaudeIntegration(settingsURL: settings, binDir: bin, stateURL: dir.appending(path: "s.json"))
            let term = bin.appending(path: "term-claude").path
            #expect(throws: ClaudeIntegrationError.missingBinary(term)) { try i.apply(.init(enableTerm: true)) }
            #expect(throws: ClaudeIntegrationError.missingBinary(bin.appending(path: "terminator-awake").path)) {
                try i.apply(.init(enableKeepAwake: true))
            }
            #expect(try String(contentsOf: settings, encoding: .utf8) == "{}\n")

            // Present but not executable is still refused; executable works.
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            for tool in ["term-claude", "terminator-awake"] { try Data("#!/bin/sh\n".utf8).write(to: bin.appending(path: tool)) }
            #expect(throws: ClaudeIntegrationError.missingBinary(term)) { try i.apply(.init(enableTerm: true)) }
            for tool in ["term-claude", "terminator-awake"] {
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appending(path: tool).path)
            }
            try i.apply(.init(enableTerm: true, enableKeepAwake: true))
            #expect(i.status().brokenBinaries.isEmpty)

            // Turning off never needs the binaries (the app may already be gone).
            try FileManager.default.removeItem(at: bin)
            #expect(Set(i.status().brokenBinaries) == [term, bin.appending(path: "terminator-awake").path])
            try i.apply(.init(enableTerm: false, enableKeepAwake: false))
            #expect(i.status().brokenBinaries.isEmpty)
        }
    }

    @Test func repointMovesOldLocationsToBinDir() throws {
        try withTempDir { dir in
            let settings = dir.appending(path: "settings.json")
            let old = "/Users/someone/.local/bin"
            let json = """
                {
                  "env": {"A": "1", "CLAUDE_CODE_SHELL_PREFIX": "\(old)/term --claude-prefix"},
                  "hooks": {
                    "Stop": [{"hooks": [{"type": "command", "command": "other stop"}]}, {"hooks": [{"type": "command", "command": "\(old)/terminator-awake stop", "timeout": 5}]}],
                    "UserPromptSubmit": [{"hooks": [{"type": "command", "command": "\(old)/terminator-awake prompt", "timeout": 5}]}]
                  }
                }

                """
            try Data(json.utf8).write(to: settings)
            let bin = dir.appending(path: "new bin", directoryHint: .isDirectory)
            let i = ClaudeIntegration(
                settingsURL: settings, binDir: bin, stateURL: dir.appending(path: "s.json"), isExecutable: { $0.hasPrefix(bin.path) })
            #expect(i.status().pointsElsewhere)
            #expect(i.status().brokenBinaries.count == 2)

            let backup = try #require(try i.repoint())
            #expect(try String(contentsOf: backup, encoding: .utf8) == json)
            let root = try JSONValue.parse(Data(contentsOf: settings))
            #expect(root["env"]?["CLAUDE_CODE_SHELL_PREFIX"]?.stringValue == bin.appending(path: "term-claude").path)
            #expect(root["env"]?["A"]?.stringValue == "1")
            let stop = root["hooks"]?["Stop"]?.arrayElements
            #expect(stop?[0]["hooks"]?.arrayElements?[0]["command"]?.stringValue == "other stop")
            #expect(stop?[1]["hooks"]?.arrayElements?[0]["command"]?.stringValue == "'\(bin.appending(path: "terminator-awake").path)' stop")
            #expect(stop?[1]["hooks"]?.arrayElements?[0]["timeout"] != nil)
            #expect(!i.status().pointsElsewhere && i.status().brokenBinaries.isEmpty)
            #expect(try i.repoint() == nil)  // nothing left to do
        }
    }

    @Test func olderPrefixFormsAreOursAndRepairMovesThemToTermClaude() throws {
        try withTempDir { dir in
            // A bare path (spaces allowed): Claude spawns MCP servers with the whole prefix as the program.
            let bin = dir.appending(path: "Application Support/bin", directoryHint: .isDirectory)
            let term = bin.appending(path: "term").path, alias = bin.appending(path: "term-claude").path
            #expect(ClaudeIntegration.parsePrefix(alias) == alias)
            #expect(ClaudeIntegration.parsePrefix("\(term) --claude-prefix") == term)
            #expect(ClaudeIntegration.parsePrefix("'\(term)' --claude-prefix") == term)
            #expect(ClaudeIntegration.parsePrefix("/usr/bin/other --claude-prefix") == nil)
            #expect(ClaudeIntegration.parsePrefix("/usr/bin/term-claude-x") == nil)
            #expect(ClaudeIntegration.parsePrefix("term-claude") == nil)  // not absolute

            for old in ["\(term) --claude-prefix", "'\(term)' --claude-prefix"] {
                let settings = dir.appending(path: "settings.json")
                try Data(#"{"env":{"CLAUDE_CODE_SHELL_PREFIX":"\#(old)"}}"#.utf8).write(to: settings)
                let i = ClaudeIntegration(
                    settingsURL: settings, binDir: bin, stateURL: dir.appending(path: "s.json"), isExecutable: { _ in true })
                #expect(i.status().termPrefix == .on)
                #expect(i.status().pointsElsewhere)
                try #require(try i.repoint() != nil)
                let prefix = try JSONValue.parse(Data(contentsOf: settings))["env"]?["CLAUDE_CODE_SHELL_PREFIX"]?.stringValue
                #expect(prefix == alias)
                #expect(!i.status().pointsElsewhere)
            }
        }
    }

    @Test func repointRefusesWhenCopiesAreMissing() throws {
        try withTempDir { dir in
            let settings = dir.appending(path: "settings.json")
            let json = #"{"env":{"CLAUDE_CODE_SHELL_PREFIX":"/old/term --claude-prefix"}}"#
            try Data(json.utf8).write(to: settings)
            let i = ClaudeIntegration(
                settingsURL: settings, binDir: dir.appending(path: "bin"), stateURL: dir.appending(path: "s.json"),
                isExecutable: { _ in false })
            #expect(throws: ClaudeIntegrationError.self) { try i.repoint() }
            #expect(try String(contentsOf: settings, encoding: .utf8) == json)
        }
    }

    @Test func recordIsSavedBeforeSettingsAreWritten() throws {
        try withTempDir { dir in
            let settings = dir.appending(path: "settings.json")
            let original = "{\n  \"a\": 1\n}\n"
            try Data(original.utf8).write(to: settings)
            // A state path that cannot be created: the apply must fail and leave the settings alone.
            let i = ClaudeIntegration(
                settingsURL: settings, binDir: dir, stateURL: URL(fileURLWithPath: "/dev/null/x/state.json"),
                isExecutable: { _ in true })
            #expect(throws: ClaudeIntegrationError.self) { try i.apply(.init(enableTerm: true)) }
            #expect(try String(contentsOf: settings, encoding: .utf8) == original)
        }
    }
}

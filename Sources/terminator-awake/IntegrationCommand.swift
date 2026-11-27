import Foundation
import TerminatorKit

/// `terminator-awake integration <status|preview|install|uninstall|repair> [flags]`. Returns the exit code.
func runIntegration(_ args: [String]) -> Int32 {
    var args = args[...]
    guard let action = args.popFirst() else { return usage() }
    var term = false, keepAwake = false, replace = false
    var settings: URL?, binDir: URL?, state: URL?
    while let flag = args.popFirst() {
        switch flag {
        case "--term": term = true
        case "--keep-awake": keepAwake = true
        case "--replace-caffeinate-hooks": replace = true
        case "--settings", "--bin-dir", "--state":
            guard let value = args.popFirst() else { return usage() }
            let url = URL(fileURLWithPath: (value as NSString).expandingTildeInPath)
            if flag == "--settings" { settings = url } else if flag == "--bin-dir" { binDir = url } else { state = url }
        default: return usage()
        }
    }
    let integration = ClaudeIntegration(
        settingsURL: settings ?? ClaudeIntegration.defaultSettingsURL,
        binDir: binDir ?? ClaudeIntegration.defaultBinDir,
        stateURL: state ?? TerminatorPaths.home.appending(path: "claude-integration.json"))

    func describe(_ s: ClaudeIntegration.State) -> String {
        switch s {
        case .on: "on"
        case .off: "off"
        case .conflict(let existing): "conflict (already set to \(existing))"
        }
    }

    do {
        switch action {
        case "status":
            let status = integration.status()
            if let problem = status.problem { print("problem: \(problem)") }
            print("settings: \(integration.settingsURL.path)")
            print("term: \(describe(status.termPrefix))")
            print("keep-awake: \(describe(status.keepAwake))")
            print("caffeinate hooks: \(status.caffeinateHooks.count)")
            for hook in status.caffeinateHooks { print("  \(hook.event): \(hook.command)") }
            for path in status.brokenBinaries { print("missing: \(path)") }
            if status.pointsElsewhere { print("outdated location: run `terminator-awake integration repair`") }
            return 0
        case "repair":
            let backup = try integration.repoint()
            print(backup.map { "Done. Backup: \($0.path)" } ?? "No changes needed.")
            return 0
        case "preview", "install":
            let change = ClaudeIntegration.Change(
                enableTerm: term ? true : nil, enableKeepAwake: keepAwake ? true : nil, replaceCaffeinateHooks: replace)
            if action == "preview" {
                print(try integration.preview(change).after, terminator: "")
            } else {
                let backup = try integration.apply(change)
                print(backup == integration.settingsURL ? "No changes needed." : "Done. Backup: \(backup.path)")
            }
            return 0
        case "uninstall":
            let both = !term && !keepAwake
            let backup = try integration.apply(.init(
                enableTerm: term || both ? false : nil, enableKeepAwake: keepAwake || both ? false : nil))
            print(backup == integration.settingsURL ? "No changes needed." : "Done. Backup: \(backup.path)")
            return 0
        default:
            return usage()
        }
    } catch {
        fputs("terminator-awake: \(error)\n", stderr)
        return 1
    }
}

private func usage() -> Int32 {
    fputs("""
    usage: terminator-awake integration <status|preview|install|uninstall|repair> [--term] [--keep-awake]
           [--replace-caffeinate-hooks] [--settings PATH] [--bin-dir PATH] [--state PATH]

    """, stderr)
    return 2
}

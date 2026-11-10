import Foundation
import TerminatorKit

/// Plain-words descriptions of processes.
enum Describe {
    static func subtitle(_ p: ClassifiedProcess) -> String {
        let s = p.snapshot
        switch p.role {
        case .chromeBrowser: return "Main browser process. Quitting it closes every tab"
        case .chromeRenderer: return "Runs the web pages in one or more tabs"
        case .chromeGPU: return "Draws the screen for every tab"
        case .chromeUtility: return "Background service for the browser"
        case .chromeOther: return "Browser helper"
        case .vscodeMain: return "The editor's main process. Quitting it closes every window"
        case .vscodeWindow: return "Draws one editor window"
        case .vscodeGPU: return "Draws the screen for every window"
        case .vscodeExtensionHost: return "Runs the extensions for one window"
        case .vscodeLanguageServer(let id): return "Code intelligence from \(id)"
        case .vscodePtyHost: return "Manages the integrated terminals"
        case .vscodeTerminal(let cwd): return "Terminal shell" + (cwd.map { " in \(Format.path($0))" } ?? "")
        case .vscodeService: return "Editor background service"
        case .claudeDesktopMain: return "The Claude app's main process"
        case .claudeDesktopHelper(let kind): return "Claude app \(kind.lowercased()) helper"
        case .claudeDesktopMCP(let command): return "Tool server for Claude: \(Format.middle(command, limit: 70))"
        case .claudeCodeSession(let origin):
            return "Claude Code session in \(Format.path(s.cwd)) (\(Format.originName(origin)))"
        case .claudeSessionChild: return "Started by Claude Code: \(Format.middle(commandLine(s), limit: 70))"
        case .other:
            return Format.middle(commandLine(s), limit: 90)
        }
    }

    static func commandLine(_ s: ProcessSnapshot) -> String {
        let args = s.arguments
        guard !args.isEmpty else { return s.executablePath.map(Format.path) ?? s.name }
        var parts = args
        parts[0] = parts[0].split(separator: "/").last.map(String.init) ?? parts[0]
        return parts.map(Format.path).joined(separator: " ")
    }

    static func symbol(_ p: ClassifiedProcess) -> String {
        switch p.role {
        case .chromeBrowser, .vscodeMain, .claudeDesktopMain: "macwindow"
        case .chromeRenderer, .vscodeWindow: "doc.richtext"
        case .chromeGPU, .vscodeGPU: "cpu"
        case .vscodeExtensionHost: "puzzlepiece.extension"
        case .vscodeLanguageServer: "curlybraces"
        case .vscodePtyHost, .vscodeTerminal: "terminal"
        case .claudeCodeSession: "sparkles"
        case .claudeDesktopMCP: "server.rack"
        case .claudeSessionChild: "arrow.turn.down.right"
        default: "gearshape"
        }
    }
}

/// Who started a process, found by walking its ancestors.
@MainActor
enum Launcher {
    static let terminalApps: Set<String> = [
        "Terminal", "iTerm2", "iTerm", "Ghostty", "Warp", "kitty", "Alacritty", "WezTerm", "Hyper", "Tabby",
    ]

    /// Nearest ancestor that is a VS Code terminal, Claude session, Docker, terminal app or launchd.
    static func describe(pid: Int32, in model: AppModel) -> String {
        var current = model.processIndex[pid]
        var seen: Set<Int32> = [pid]
        while let p = current {
            let ppid = p.snapshot.ppid
            if ppid <= 1 { return "launchd" }
            guard let parent = model.processIndex[ppid], seen.insert(ppid).inserted else {
                return "—"
            }
            if let label = label(for: parent) { return label }
            current = parent
        }
        return "—"
    }

    private static func label(for p: ClassifiedProcess) -> String? {
        switch p.role {
        case .vscodeTerminal: return "\(p.appName) terminal"
        case .claudeCodeSession: return "Claude Code session in \(Format.path(p.snapshot.cwd))"
        default: break
        }
        let path = p.snapshot.executablePath ?? ""
        if path.contains("/Docker.app/") || p.snapshot.name.hasPrefix("com.docker") || p.snapshot.name == "docker" {
            return "Docker"
        }
        if p.family == .other, terminalApps.contains(p.snapshot.name), path.contains(".app/") { return p.snapshot.name }
        return nil
    }

    /// The terminal app or VS Code terminal above `pid`, for "You — <terminal>".
    static func terminalName(pid: Int32, in model: AppModel) -> String? {
        var current = model.processIndex[pid]
        var seen: Set<Int32> = [pid]
        while let p = current, p.snapshot.ppid > 1, let parent = model.processIndex[p.snapshot.ppid],
              seen.insert(parent.id).inserted
        {
            if case .vscodeTerminal = parent.role { return "\(parent.appName) terminal" }
            if parent.family == .other, terminalApps.contains(parent.snapshot.name) { return parent.snapshot.name }
            current = parent
        }
        return nil
    }
}

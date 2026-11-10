import Foundation

public enum AppFamily: String, Sendable { case chrome, vscode, claude, other }

public enum ClaudeOrigin: String, Sendable { case desktop, vscode, cli }

public enum ProcessRole: Sendable, Hashable {
    case chromeBrowser, chromeRenderer, chromeGPU, chromeUtility, chromeOther
    case vscodeMain, vscodeWindow, vscodeGPU, vscodeExtensionHost
    case vscodeLanguageServer(extensionId: String)
    case vscodePtyHost
    case vscodeTerminal(cwd: String?)
    case vscodeService
    case claudeDesktopMain
    case claudeDesktopHelper(kind: String)
    case claudeDesktopMCP(command: String)
    case claudeCodeSession(origin: ClaudeOrigin)
    case claudeSessionChild
    case other
}

public struct ClassifiedProcess: Sendable, Identifiable {
    public let sample: ProcessSample
    public let family: AppFamily
    /// "Google Chrome", "Brave Browser", "Cursor", "Visual Studio Code", "Claude", ...
    public let appName: String
    public let role: ProcessRole
    public let displayName: String
    /// The session, extension host, pty host, terminal or MCP wrapper this process nests under.
    public let parentGroupPid: Int32?
    public var id: Int32 { sample.snapshot.pid }
}

public enum ProcessClassifier {
    public static func classify(_ samples: [ProcessSample]) -> [ClassifiedProcess] {
        let context = Context(samples)
        var results: [ClassifiedProcess] = samples.map { context.classifyOne($0) }
        // Second pass: plain processes running under a VS Code terminal nest under its shell.
        let roles = Dictionary(results.map { ($0.id, $0.role) }, uniquingKeysWith: { a, _ in a })
        for index in results.indices where results[index].role == .other {
            let old = results[index]
            if let shell = context.ancestors(of: old.id).first(where: {
                if case .vscodeTerminal = roles[$0] { return true }
                return false
            }) {
                results[index] = ClassifiedProcess(
                    sample: old.sample, family: old.family, appName: old.appName, role: old.role,
                    displayName: old.displayName, parentGroupPid: shell)
            }
        }
        return results
    }
}

// MARK: - Context

private struct Bundle {
    let appName: String
    /// Path components after the outermost `.app`.
    let rest: [String]
    let exeName: String
}

private struct Context {
    let byPid: [Int32: ProcessSample]
    let children: [Int32: [ProcessSample]]

    init(_ samples: [ProcessSample]) {
        byPid = Dictionary(samples.map { ($0.snapshot.pid, $0) }, uniquingKeysWith: { a, _ in a })
        children = Dictionary(grouping: samples, by: { $0.snapshot.ppid })
    }

    // MARK: Tree helpers

    /// Ancestor pids that are present in the sample, nearest first (cycle- and depth-safe).
    func ancestors(of pid: Int32) -> [Int32] {
        var result: [Int32] = []
        var seen: Set<Int32> = [pid]
        var current = pid
        while result.count < 64, let ppid = byPid[current]?.snapshot.ppid, ppid > 1, byPid[ppid] != nil,
              seen.insert(ppid).inserted {
            result.append(ppid)
            current = ppid
        }
        return result
    }

    // MARK: Per-process predicates

    func bundle(_ s: ProcessSnapshot) -> Bundle? {
        guard let path = s.executablePath ?? s.arguments.first, path.hasPrefix("/") else { return nil }
        let parts = path.split(separator: "/").map(String.init)
        // Chrome relaunches from a code-sign clone whose bundle is named "Google Chrome.app.bundle".
        let suffixes = [".app.bundle", ".app"]
        guard let appIndex = parts.firstIndex(where: { part in suffixes.contains { part.hasSuffix($0) } }) else {
            return nil
        }
        let suffix = suffixes.first { parts[appIndex].hasSuffix($0) }!
        return Bundle(
            appName: String(parts[appIndex].dropLast(suffix.count)), rest: Array(parts[(appIndex + 1)...]),
            exeName: parts.last ?? "")
    }

    func isSession(_ s: ProcessSnapshot) -> Bool {
        guard let path = s.executablePath ?? s.arguments.first else { return false }
        return isClaudeCodePath(path)
    }

    func isClaudeCodePath(_ path: String) -> Bool {
        path.split(separator: "/").last == "claude" || path.contains("/claude/versions/")
    }

    func origin(of s: ProcessSnapshot) -> ClaudeOrigin {
        let path = s.executablePath ?? s.arguments.first ?? ""
        if path.contains("/extensions/anthropic.claude-code-") { return .vscode }
        if path.contains("/Application Support/Claude/claude-code/") { return .desktop }
        return .cli
    }

    /// Command after `--` when `s` is Claude desktop's `disclaimer` wrapper.
    func disclaimerCommand(_ s: ProcessSnapshot) -> [String]? {
        guard let b = bundle(s), b.appName == "Claude", b.exeName == "disclaimer" else { return nil }
        guard let dash = s.arguments.firstIndex(of: "--") else { return [] }
        return Array(s.arguments[(dash + 1)...])
    }

    func mcpWrapperCommand(_ s: ProcessSnapshot) -> [String]? {
        guard let cmd = disclaimerCommand(s), let first = cmd.first, !isClaudeCodePath(first) else { return nil }
        return cmd
    }

    func isShell(_ s: ProcessSnapshot) -> Bool {
        let base = (s.executablePath ?? s.arguments.first ?? "").split(separator: "/").last.map(String.init) ?? ""
        return ["zsh", "bash", "fish", "sh"].contains(base)
    }

    func argValue(_ s: ProcessSnapshot, _ key: String) -> String? {
        let prefix = "--\(key)="
        return s.arguments.dropFirst().first(where: { $0.hasPrefix(prefix) }).map { String($0.dropFirst(prefix.count)) }
    }

    func variant(_ exeName: String) -> String? {
        guard let open = exeName.lastIndex(of: "("), let close = exeName.lastIndex(of: ")"), open < close else {
            return nil
        }
        return String(exeName[exeName.index(after: open)..<close])
    }

    // MARK: VS Code

    static let vscodeApps: Set<String> = [
        "Visual Studio Code", "Visual Studio Code - Insiders", "Cursor", "Windsurf", "VSCodium", "VSCodium - Insiders",
    ]

    func isExtensionHost(_ s: ProcessSnapshot) -> Bool {
        guard let b = bundle(s), Self.vscodeApps.contains(b.appName), b.exeName.contains(" Helper") else { return false }
        return variant(b.exeName) == "Plugin" && argValue(s, "type") == "utility"
    }

    func isPtyHost(_ s: ProcessSnapshot) -> Bool {
        guard let b = bundle(s), Self.vscodeApps.contains(b.appName), b.exeName.contains(" Helper") else { return false }
        let v = variant(b.exeName)
        guard v == nil, argValue(s, "type") == "utility" else { return false }
        return (children[s.pid] ?? []).contains { isShell($0.snapshot) }
    }

    static let extensionDirMarkers = [
        "/.vscode/extensions/", "/.vscode-insiders/extensions/", "/.cursor/extensions/",
        "/.windsurf/extensions/", "/.vscode-oss/extensions/",
    ]
    static let builtinMarker = "/Resources/app/extensions/"

    /// Extension id from the first argument / path that points into an extensions directory.
    func extensionId(_ s: ProcessSnapshot) -> String? {
        for text in s.arguments + [s.executablePath ?? ""] {
            for marker in Self.extensionDirMarkers {
                if let r = text.range(of: marker), let comp = firstComponents(text[r.upperBound...]).first {
                    return stripVersion(comp)
                }
            }
            if let r = text.range(of: Self.builtinMarker) {
                let comps = firstComponents(text[r.upperBound...])
                if comps.first == "node_modules", comps.count > 1 { return comps[1] }
                if let comp = comps.first { return comp }
            }
        }
        return nil
    }

    private func firstComponents(_ text: Substring) -> [String] {
        text.split(separator: "/").prefix(2).map(String.init)
    }

    /// `dbaeumer.vscode-eslint-3.0.34` -> `dbaeumer.vscode-eslint`; also drops platform suffixes.
    private func stripVersion(_ folder: String) -> String {
        if let r = folder.range(of: #"-\d+\.\d+\.\d+.*$"#, options: .regularExpression) {
            return String(folder[..<r.lowerBound])
        }
        return folder
    }

    // MARK: Classification

    func classifyOne(_ sample: ProcessSample) -> ClassifiedProcess {
        let s = sample.snapshot

        func make(_ family: AppFamily, _ app: String, _ role: ProcessRole, _ display: String, _ group: Int32? = nil)
            -> ClassifiedProcess
        {
            ClassifiedProcess(
                sample: sample, family: family, appName: app, role: role, displayName: display, parentGroupPid: group)
        }

        // 1. Claude Code sessions beat every other rule.
        if isSession(s) {
            let isNativeHost = s.arguments.contains("--chrome-native-host")
            let label = isNativeHost ? "Chrome native host" : s.cwd.map(dirLabel)
            return make(
                .claude, "Claude", .claudeCodeSession(origin: origin(of: s)),
                label.map { "Claude Code — \($0)" } ?? "Claude Code")
        }
        // 2. Anything below a session belongs to it.
        let chain = ancestors(of: s.pid)
        if let session = chain.first(where: { byPid[$0].map { isSession($0.snapshot) } ?? false }) {
            return make(.claude, "Claude", .claudeSessionChild, s.name, session)
        }
        // 3. Descendants of an MCP wrapper belong to that MCP server.
        if let wrapper = chain.first(where: { byPid[$0].flatMap { mcpWrapperCommand($0.snapshot) } != nil }),
           let cmd = mcpWrapperCommand(byPid[wrapper]!.snapshot)
        {
            return make(.claude, "Claude", .claudeDesktopMCP(command: cmd.joined(separator: " ")), "MCP: \(mcpName(cmd))", wrapper)
        }

        // 4. VS Code children that live outside the app bundle: language servers and terminals.
        if let hit = classifyVSCodeSatellite(s, chain, make) { return hit }

        guard let b = bundle(s) else { return make(.other, s.name, .other, s.name) }
        let isMain = b.rest.count == 3 && b.rest[0] == "Contents" && b.rest[1] == "MacOS"

        // 5. Claude desktop.
        if b.appName == "Claude" {
            if isMain && b.exeName == "Claude" { return make(.claude, "Claude", .claudeDesktopMain, "Claude") }
            if let cmd = disclaimerCommand(s) {
                if let first = cmd.first, !isClaudeCodePath(first) {
                    let parent = s.ppid > 1 && byPid[s.ppid] != nil ? s.ppid : nil
                    return make(
                        .claude, "Claude", .claudeDesktopMCP(command: cmd.joined(separator: " ")),
                        "MCP: \(mcpName(cmd))", parent)
                }
                return make(.claude, "Claude", .claudeDesktopHelper(kind: "disclaimer"), "Claude — session wrapper")
            }
            let kind = helperKind(b.exeName, s)
            return make(.claude, "Claude", .claudeDesktopHelper(kind: kind), "Claude — \(kind)")
        }

        // 6. VS Code family.
        if Self.vscodeApps.contains(b.appName) { return classifyVSCode(sample, b, chain, make) }

        // 7. Chrome family.
        if isChromeApp(b.appName) { return classifyChrome(s, b, isMain, make) }

        return make(.other, s.name, .other, s.name)
    }

    /// Language servers (below an extension host, with an extension path in their arguments) and
    /// terminal shells (directly under the pty host). Neither runs from inside the app bundle.
    private func classifyVSCodeSatellite(
        _ s: ProcessSnapshot, _ chain: [Int32],
        _ make: (AppFamily, String, ProcessRole, String, Int32?) -> ClassifiedProcess
    ) -> ClassifiedProcess? {
        if let host = chain.first(where: { byPid[$0].map { isExtensionHost($0.snapshot) } ?? false }),
           let id = extensionId(s), let app = bundle(byPid[host]!.snapshot)?.appName
        {
            return make(.vscode, app, .vscodeLanguageServer(extensionId: id), id, host)
        }
        if isShell(s), let parent = byPid[s.ppid], isPtyHost(parent.snapshot),
           let app = bundle(parent.snapshot)?.appName
        {
            let shell = (s.executablePath ?? s.arguments.first ?? "").split(separator: "/").last.map(String.init) ?? s.name
            let running = (children[s.pid] ?? []).max { $0.snapshot.startTime < $1.snapshot.startTime }?.snapshot.name
            let head = s.cwd.map { "Terminal — \(dirLabel($0))" } ?? "Terminal"
            return make(.vscode, app, .vscodeTerminal(cwd: s.cwd), "\(head) · \(running ?? shell)", s.ppid)
        }
        return nil
    }

    private func classifyVSCode(
        _ sample: ProcessSample, _ b: Bundle, _ chain: [Int32],
        _ make: (AppFamily, String, ProcessRole, String, Int32?) -> ClassifiedProcess
    ) -> ClassifiedProcess {
        let s = sample.snapshot
        let app = b.appName
        let isMain = b.rest.count == 3 && b.rest[0] == "Contents" && b.rest[1] == "MacOS"
        if isMain { return make(.vscode, app, .vscodeMain, app, nil) }

        if b.exeName.contains(" Helper") {
            let type = argValue(s, "type")
            let v = variant(b.exeName)
            if type == "gpu-process" || v == "GPU" { return make(.vscode, app, .vscodeGPU, "GPU process", nil) }
            if type == "renderer" || v == "Renderer" { return make(.vscode, app, .vscodeWindow, "Window", nil) }
            if isExtensionHost(s) { return make(.vscode, app, .vscodeExtensionHost, "Extension host", nil) }
            if isPtyHost(s) { return make(.vscode, app, .vscodePtyHost, "Terminal host", nil) }
            let sub = argValue(s, "utility-sub-type").map(friendlyUtilityName)
            return make(.vscode, app, .vscodeService, sub ?? "Service", nil)
        }
        return make(.vscode, app, .vscodeService, s.name, nil)
    }

    private func classifyChrome(
        _ s: ProcessSnapshot, _ b: Bundle, _ isMain: Bool,
        _ make: (AppFamily, String, ProcessRole, String, Int32?) -> ClassifiedProcess
    ) -> ClassifiedProcess {
        let app = b.appName
        // Helper names change between Chrome versions ("Aperitif Renderer"), so go by --type.
        switch argValue(s, "type") {
        case "renderer": return make(.chrome, app, .chromeRenderer, "Renderer", nil)
        case "gpu-process": return make(.chrome, app, .chromeGPU, "GPU process", nil)
        case "utility":
            let name = argValue(s, "utility-sub-type").map(friendlyUtilityName) ?? "Utility"
            return make(.chrome, app, .chromeUtility, name, nil)
        case .some(let other): return make(.chrome, app, .chromeOther, other, nil)
        case nil:
            if isMain { return make(.chrome, app, .chromeBrowser, app, nil) }
            return make(.chrome, app, .chromeOther, b.exeName, nil)
        }
    }

    private func isChromeApp(_ name: String) -> Bool {
        name == "Arc" || name == "Chromium" || name.hasPrefix("Google Chrome") || name.hasPrefix("Brave Browser")
            || name.hasPrefix("Microsoft Edge")
    }

    // MARK: Naming

    private func dirLabel(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? "/"
    }

    /// `network.mojom.NetworkService` -> "Network service".
    private func friendlyUtilityName(_ subType: String) -> String {
        let last = subType.split(separator: ".").last.map(String.init) ?? subType
        var words = ""
        for ch in last {
            if ch == "_" { words.append(" "); continue }
            if ch.isUppercase, !words.isEmpty, words.last != " " { words.append(" ") }
            words.append(contentsOf: ch.lowercased())
        }
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// "Renderer" from `Claude Helper (Renderer)`, else from `--type`, else "Helper".
    private func helperKind(_ exeName: String, _ s: ProcessSnapshot) -> String {
        if let v = variant(exeName) { return v }
        switch argValue(s, "type") {
        case "gpu-process": return "GPU"
        case "utility": return argValue(s, "utility-sub-type").map(friendlyUtilityName) ?? "Utility"
        case .some(let t): return t.prefix(1).uppercased() + t.dropFirst()
        case nil: return exeName.contains(" Helper") ? "Helper" : exeName
        }
    }

    private static let interpreters: Set<String> = [
        "node", "uv", "uvx", "npx", "bunx", "bun", "deno", "ruby", "bash", "sh", "zsh", "env", "pnpm", "yarn",
    ]
    private static let skippedSubcommands: Set<String> = ["run", "exec", "dlx", "tool", "x"]
    private static let genericStems: Set<String> = ["index", "main", "server", "cli", "run", "start", "mcp", "app"]
    private static let genericDirs: Set<String> = ["build", "dist", "src", "lib", "out", "bin"]

    /// "image-resolver-mcp" for `node …/image-resolver-mcp/build/index.js`; the binary name otherwise.
    private func mcpName(_ cmd: [String]) -> String {
        guard let first = cmd.first else { return "MCP server" }
        let base = first.split(separator: "/").last.map(String.init) ?? first
        guard Self.interpreters.contains(base) || base.hasPrefix("python"),
              let script = cmd.dropFirst().first(where: { !$0.hasPrefix("-") && !Self.skippedSubcommands.contains($0) })
        else { return base }
        var parts = script.split(separator: "/").map(String.init)
        guard var name = parts.popLast() else { return base }
        let stem = name.split(separator: ".").first.map(String.init) ?? name
        if Self.genericStems.contains(stem) {
            while let dir = parts.popLast() {
                if !Self.genericDirs.contains(dir) { name = dir; break }
            }
        } else if !name.hasPrefix("@"), let at = name.firstIndex(of: "@"), at != name.startIndex {
            name = String(name[..<at])
        }
        return name
    }
}

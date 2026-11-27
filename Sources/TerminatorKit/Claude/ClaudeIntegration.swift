import Foundation

public enum ClaudeIntegrationError: Error, Equatable, Sendable, CustomStringConvertible {
    /// Another `CLAUDE_CODE_SHELL_PREFIX` is already set; it is never overwritten.
    case prefixConflict(existing: String)
    case unreadableSettings(String)
    case unexpectedShape(String)
    case replaceNeedsKeepAwake
    /// The `term` / `terminator-awake` binary the setting would point at is missing or not executable.
    case missingBinary(String)
    /// The bookkeeping that makes "off" undo exactly our edit could not be saved, so nothing was changed.
    case cannotSaveRecord(String)

    public var description: String {
        switch self {
        case .prefixConflict(let existing): "CLAUDE_CODE_SHELL_PREFIX is already set to \(existing)"
        case .unreadableSettings(let why): "Cannot read the Claude settings file: \(why)"
        case .unexpectedShape(let what): "Unexpected structure in the Claude settings file: \(what)"
        case .replaceNeedsKeepAwake: "Replacing caffeinate hooks only makes sense together with keep-awake"
        case .missingBinary(let path): "\(path) is missing or not executable. Install or repair the command-line tools first."
        case .cannotSaveRecord(let why): "Could not save the undo record, so the Claude settings were not changed: \(why)"
        }
    }
}

/// Opt-in changes to Claude Code's `settings.json`: route Bash commands through `term`, and keep
/// the Mac awake per session with `terminator-awake` hooks. Edits are order-preserving, every
/// write is preceded by a backup, and what was added/removed is recorded so "off" undoes exactly that.
public struct ClaudeIntegration: Sendable {
    public static let prefixKey = "CLAUDE_CODE_SHELL_PREFIX"

    public enum State: Equatable, Sendable {
        case on, off
        case conflict(existing: String)
    }

    public struct FoundHook: Equatable, Sendable {
        public var event: String
        public var command: String
    }

    public struct Status: Equatable, Sendable {
        public var termPrefix: State
        public var keepAwake: State
        public var caffeinateHooks: [FoundHook]
        /// Set when the settings file exists but cannot be parsed.
        public var problem: String?
        /// Binaries that our prefix or hooks in the settings point at but that are missing or not
        /// executable. While any exist, Claude's Bash tool (prefix) or hooks fail, so the app offers a repair.
        public var brokenBinaries: [String] = []
        /// Our prefix or hooks point somewhere other than `binDir` (an older build used `~/.local/bin`);
        /// `repoint()` fixes that.
        public var pointsElsewhere = false
    }

    public struct Change: Equatable, Sendable {
        public var enableTerm: Bool?
        public var enableKeepAwake: Bool?
        public var replaceCaffeinateHooks: Bool

        public init(enableTerm: Bool? = nil, enableKeepAwake: Bool? = nil, replaceCaffeinateHooks: Bool = false) {
            self.enableTerm = enableTerm
            self.enableKeepAwake = enableKeepAwake
            self.replaceCaffeinateHooks = replaceCaffeinateHooks
        }
    }

    public let settingsURL: URL
    public let binDir: URL
    public let stateURL: URL

    /// `$TERMINATOR_CLAUDE_SETTINGS` if set, else `~/.claude/settings.json`.
    public static var defaultSettingsURL: URL {
        if let override = ProcessInfo.processInfo.environment["TERMINATOR_CLAUDE_SETTINGS"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        return URL(fileURLWithPath: NSHomeDirectory()).appending(path: ".claude/settings.json")
    }

    /// `$TERMINATOR_BIN_DIR` if set (for testing), else the stable copy directory
    /// `~/Library/Application Support/Terminator/bin` (`TerminatorPaths.binDir`). Settings never point
    /// into the `.app`, so moving or deleting the app cannot break Claude's Bash tool.
    public static var defaultBinDir: URL {
        if let override = ProcessInfo.processInfo.environment["TERMINATOR_BIN_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return TerminatorPaths.binDir
    }

    let isExecutable: @Sendable (String) -> Bool

    public init(
        settingsURL: URL = ClaudeIntegration.defaultSettingsURL,
        binDir: URL = ClaudeIntegration.defaultBinDir,
        stateURL: URL = TerminatorPaths.home.appending(path: "claude-integration.json"),
        isExecutable: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) {
        self.settingsURL = settingsURL
        self.binDir = binDir
        self.stateURL = stateURL
        self.isExecutable = isExecutable
    }

    // MARK: - Public API

    public func status() -> Status {
        let doc: Document
        do { doc = try load() } catch {
            return Status(termPrefix: .off, keepAwake: .off, caffeinateHooks: [], problem: "\(error)")
        }
        return Status(
            termPrefix: termState(doc.root), keepAwake: keepAwakeState(doc.root),
            caffeinateHooks: foundCaffeinateHooks(doc.root), problem: nil,
            brokenBinaries: brokenBinaries(doc.root), pointsElsewhere: repointed(doc.root) != doc.root)
    }

    /// Rewrites our prefix and hooks that point at another location (for example `~/.local/bin`, used by
    /// older builds) to `binDir`, after a backup. Nothing else changes and the undo record stays valid,
    /// since no hook moves. Returns the backup's URL, or nil when nothing needed rewriting.
    @discardableResult
    public func repoint() throws -> URL? {
        let doc = try load()
        let newRoot = repointed(doc.root)
        guard newRoot != doc.root else { return nil }
        for tool in ["term-claude", "terminator-awake"] {
            let path = binDir.appending(path: tool).path
            guard isExecutable(path) else { throw ClaudeIntegrationError.missingBinary(path) }
        }
        let target = settingsURL.resolvingSymlinksInPath()
        let fm = FileManager.default
        let backup = backupURL(for: target)
        let permissions = (try? fm.attributesOfItem(atPath: target.path))?[.posixPermissions] as? NSNumber
        try fm.copyItem(at: target, to: backup)
        try Data(render(newRoot, doc).utf8).write(to: target, options: .atomic)
        if let permissions { try? fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: target.path) }
        return backup
    }

    /// `root` with our prefix and hook commands pointing at `binDir`.
    private func repointed(_ original: JSONValue) -> JSONValue {
        var root = original
        if termState(root) == .on, root["env"]?[Self.prefixKey]?.stringValue != prefixValue, var env = root["env"] {
            env.setValue(.string(prefixValue), forKey: Self.prefixKey)
            root.setValue(env, forKey: "env")
        }
        guard var rootPairs = root.objectPairs, let hi = rootPairs.firstIndex(where: { $0.0 == "hooks" }),
              var events = rootPairs[hi].1.objectPairs else { return root }
        var changed = false
        for ei in events.indices {
            guard var groups = events[ei].1.arrayElements else { continue }
            for g in groups.indices {
                guard var groupPairs = groups[g].objectPairs,
                      let hk = groupPairs.firstIndex(where: { $0.0 == "hooks" }),
                      var hooks = groupPairs[hk].1.arrayElements else { continue }
                for h in hooks.indices {
                    guard let command = hooks[h]["command"]?.stringValue, let parsed = Self.parseOurs(command) else { continue }
                    let wanted = hookCommand(parsed.arg)
                    guard command != wanted else { continue }
                    hooks[h].setValue(.string(wanted), forKey: "command")
                    changed = true
                }
                groupPairs[hk].1 = .array(hooks)
                groups[g] = .object(groupPairs)
            }
            events[ei].1 = .array(groups)
        }
        guard changed else { return root }
        rootPairs[hi].1 = .object(events)
        return .object(rootPairs)
    }

    /// Our prefix and hooks that point at something that no longer runs.
    private func brokenBinaries(_ root: JSONValue) -> [String] {
        var paths: [String] = []
        if let s = root["env"]?[Self.prefixKey]?.stringValue, let exe = Self.parsePrefix(s) {
            paths.append(exe)
        }
        for (event, _) in root["hooks"]?.objectPairs ?? [] {
            for command in commands(in: root, event: event) {
                if let parsed = Self.parseOurs(command) { paths.append(parsed.exe) }
            }
        }
        var seen = Set<String>()
        return paths.filter { seen.insert($0).inserted && !isExecutable($0) }
    }

    /// Refuses to point Claude at a binary that is not there.
    private func requireBinaries(for change: Change) throws {
        if change.enableTerm == true {
            let path = binDir.appending(path: "term-claude").path
            guard isExecutable(path) else { throw ClaudeIntegrationError.missingBinary(path) }
        }
        if change.enableKeepAwake == true {
            let path = binDir.appending(path: "terminator-awake").path
            guard isExecutable(path) else { throw ClaudeIntegrationError.missingBinary(path) }
        }
    }

    public func preview(_ change: Change) throws -> (before: String, after: String) {
        try requireBinaries(for: change)
        let doc = try load()
        var record = loadRecords()[recordKey] ?? Record()
        let newRoot = try plan(change, root: doc.root, record: &record)
        return (doc.text, newRoot == doc.root ? doc.text : render(newRoot, doc))
    }

    /// Applies `change` after backing up the settings file. Returns the backup's URL. When the
    /// change alters nothing, nothing is written and `settingsURL` itself is returned; when the
    /// settings file did not exist there is nothing to back up and the (absent) backup path is returned.
    @discardableResult
    public func apply(_ change: Change) throws -> URL {
        try requireBinaries(for: change)
        let doc = try load()
        var records = loadRecords()
        var record = records[recordKey] ?? Record()
        let newRoot = try plan(change, root: doc.root, record: &record)
        if newRoot == doc.root { return settingsURL }

        let target = settingsURL.resolvingSymlinksInPath()
        let fm = FileManager.default
        let backup = backupURL(for: target)
        var permissions: NSNumber?
        if doc.existed {
            permissions = (try? fm.attributesOfItem(atPath: target.path))?[.posixPermissions] as? NSNumber
            try fm.copyItem(at: target, to: backup)
        }
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)

        // The record is what lets "off" undo exactly this edit: save it BEFORE touching the settings, and
        // give up (settings untouched) if it cannot be saved.
        let previousRecords = records
        records[recordKey] = record.isEmpty ? nil : record
        do { try saveRecords(records) } catch {
            throw ClaudeIntegrationError.cannotSaveRecord("\(error)")
        }
        do {
            try Data(render(newRoot, doc).utf8).write(to: target, options: .atomic)
        } catch {
            try? saveRecords(previousRecords)  // the settings did not change, so neither should the record
            throw error
        }
        if let permissions { try? fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: target.path) }
        return backup
    }

    // MARK: - Hook table

    private static let hookSpecs: [(event: String, sub: String, matcher: String?)] = [
        ("UserPromptSubmit", "prompt", nil),
        ("PreToolUse", "activity", "*"),
        ("PostToolUse", "activity", "*"),
        ("Stop", "stop", nil),
        ("SessionEnd", "end", nil),
    ]

    /// A bare path to `term-claude`, no flag and no quotes. Claude Code launches MCP servers by spawning the
    /// whole prefix as one program, and for Bash it quotes the program part itself, so a flag breaks every MCP
    /// server and quotes become part of the file name. A space in the path ("Application Support") is fine.
    private var prefixValue: String { binDir.appending(path: "term-claude").path }

    /// The executable of one of our prefix values: `<path>/term-claude`, or the older `<path>/term
    /// --claude-prefix` (also with a single-quoted path), which Repair rewrites. Nil for anything else.
    static func parsePrefix(_ value: String) -> String? {
        var exe = value.trimmingCharacters(in: .whitespaces)
        var name = "term-claude"
        let suffix = " --claude-prefix"
        if exe.hasSuffix(suffix) {
            exe = String(exe.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            name = "term"
        }
        if exe.count >= 2, exe.hasPrefix("'"), exe.hasSuffix("'") { exe = String(exe.dropFirst().dropLast()) }
        return exe.hasPrefix("/") && exe.split(separator: "/").last.map(String.init) == name ? exe : nil
    }

    private func hookCommand(_ sub: String) -> String {
        Self.shellQuoted(binDir.appending(path: "terminator-awake").path) + " " + sub
    }

    static func shellQuoted(_ s: String) -> String {
        let safe = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_@%+=:,./-")
        if !s.isEmpty, s.allSatisfy({ safe.contains($0) }) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Splits `<path>/terminator-awake <arg>` (path possibly single-quoted); nil for anything else.
    static func parseOurs(_ command: String) -> (exe: String, arg: String)? {
        let text = command.trimmingCharacters(in: .whitespaces)
        var exe: Substring
        var rest: Substring
        if text.hasPrefix("'"), let close = text.dropFirst().firstIndex(of: "'") {
            exe = text[text.index(after: text.startIndex)..<close]
            rest = text[text.index(after: close)...]
        } else {
            exe = text.prefix { !$0.isWhitespace }
            rest = text.dropFirst(exe.count)
        }
        guard exe.split(separator: "/").last == "terminator-awake" else { return nil }
        let arg = rest.trimmingCharacters(in: .whitespaces)
        guard ["prompt", "activity", "stop", "end"].contains(arg) else { return nil }
        return (String(exe), arg)
    }

    /// True for `<anything>/terminator-awake [sub]` (path possibly single-quoted).
    private static func isOurs(_ command: String, sub: String? = nil) -> Bool {
        guard let parsed = parseOurs(command) else { return false }
        return sub.map { parsed.arg == $0 } ?? true
    }

    // MARK: - Reading the document

    private struct Document {
        var root: JSONValue
        var text: String
        var existed: Bool
        var indent: Int
        var trailingNewline: Bool
    }

    private func load() throws -> Document {
        guard let data = try? Data(contentsOf: settingsURL) else {
            if FileManager.default.fileExists(atPath: settingsURL.path) {
                throw ClaudeIntegrationError.unreadableSettings("permission denied")
            }
            return Document(root: .object([]), text: "", existed: false, indent: 2, trailingNewline: true)
        }
        let text = String(decoding: data, as: UTF8.self)
        let root: JSONValue
        do { root = try JSONValue.parse(data) } catch {
            throw ClaudeIntegrationError.unreadableSettings("\(error)")
        }
        guard case .object = root else { throw ClaudeIntegrationError.unreadableSettings("top level is not an object") }
        return Document(root: root, text: text, existed: true, indent: Self.detectIndent(text), trailingNewline: text.hasSuffix("\n"))
    }

    private static func detectIndent(_ text: String) -> Int {
        for line in text.split(separator: "\n", omittingEmptySubsequences: true).dropFirst() {
            let spaces = line.prefix { $0 == " " }.count
            if spaces > 0, spaces < line.count { return min(spaces, 8) }
            if line.first == "\t" { return 2 }
        }
        return 2
    }

    private func render(_ root: JSONValue, _ doc: Document) -> String {
        String(decoding: root.serialized(indent: doc.indent), as: UTF8.self) + (doc.trailingNewline ? "\n" : "")
    }

    // MARK: - Status helpers

    private func termState(_ root: JSONValue) -> State {
        guard let value = root["env"]?[Self.prefixKey] else { return .off }
        guard let s = value.stringValue else { return .conflict(existing: String(decoding: value.serialized(indent: 0), as: UTF8.self)) }
        if s.isEmpty { return .off }
        return s == prefixValue || Self.parsePrefix(s) != nil ? .on : .conflict(existing: s)
    }

    private func keepAwakeState(_ root: JSONValue) -> State {
        Self.hookSpecs.allSatisfy { spec in
            commands(in: root, event: spec.event).contains { Self.isOurs($0, sub: spec.sub) }
        } ? .on : .off
    }

    private func commands(in root: JSONValue, event: String) -> [String] {
        (root["hooks"]?[event]?.arrayElements ?? []).flatMap { group in
            (group["hooks"]?.arrayElements ?? []).compactMap { $0["command"]?.stringValue }
        }
    }

    private func foundCaffeinateHooks(_ root: JSONValue) -> [FoundHook] {
        var found: [FoundHook] = []
        for (event, _) in root["hooks"]?.objectPairs ?? [] {
            for command in commands(in: root, event: event) where Self.mentionsCaffeinate(command) {
                found.append(FoundHook(event: event, command: command))
            }
        }
        return found
    }

    /// The command mentions `caffeinate`, or runs a script file (absolute, `~/` or `$HOME/` path)
    /// whose contents do.
    static func mentionsCaffeinate(_ command: String) -> Bool {
        if isOurs(command) { return false }
        if command.lowercased().contains("caffeinate") { return true }
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "'\"`;&|()<>"))
        for token in command.components(separatedBy: separators) where !token.isEmpty {
            var path = token
            if path.hasPrefix("~/") { path = NSHomeDirectory() + path.dropFirst(1) }
            else if path.hasPrefix("$HOME/") { path = NSHomeDirectory() + path.dropFirst(5) }
            else if path.hasPrefix("${HOME}/") { path = NSHomeDirectory() + path.dropFirst(7) }
            guard path.hasPrefix("/"),
                  let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int, size <= 512 * 1024,
                  let data = FileManager.default.contents(atPath: path) else { continue }
            if String(decoding: data, as: UTF8.self).lowercased().contains("caffeinate") { return true }
        }
        return false
    }

    // MARK: - Planning

    private func plan(_ change: Change, root original: JSONValue, record: inout Record) throws -> JSONValue {
        var root = original

        if change.replaceCaffeinateHooks, change.enableKeepAwake != true,
           !(change.enableKeepAwake == nil && keepAwakeState(root) == .on) {
            throw ClaudeIntegrationError.replaceNeedsKeepAwake
        }

        switch change.enableTerm {
        case true?:
            switch termState(root) {
            case .conflict(let existing): throw ClaudeIntegrationError.prefixConflict(existing: existing)
            case .on: break
            case .off:
                if root["env"] == nil {
                    root.setValue(.object([]), forKey: "env")
                    record.createdEnv = true
                }
                var env = root["env"]!
                guard case .object = env else { throw ClaudeIntegrationError.unexpectedShape("env is not an object") }
                env.setValue(.string(prefixValue), forKey: Self.prefixKey)
                root.setValue(env, forKey: "env")
            }
        case false?:
            if termState(root) == .on, var env = root["env"] {
                env.removeValue(forKey: Self.prefixKey)
                if env.objectPairs?.isEmpty == true, record.createdEnv {
                    root.removeValue(forKey: "env")
                } else {
                    root.setValue(env, forKey: "env")
                }
                record.createdEnv = false
            }
        case nil: break
        }

        if change.enableKeepAwake == false {
            root = try removeHooks(from: root, record: &record, recording: false, dropEmptyEvents: Set(record.createdEvents)) {
                Self.isOurs($0)
            }
            if root["hooks"]?.objectPairs?.isEmpty == true, record.createdHooks {
                root.removeValue(forKey: "hooks")
            }
            record.createdHooks = false
            record.createdEvents = []
            root = restoreRemoved(into: root, record: &record)
        }

        if change.replaceCaffeinateHooks {
            root = try removeHooks(from: root, record: &record, recording: true, dropEmptyEvents: nil) {
                Self.mentionsCaffeinate($0)
            }
        }

        if change.enableKeepAwake == true {
            root = try addHooks(to: root, record: &record)
        }
        return root
    }

    private func addHooks(to original: JSONValue, record: inout Record) throws -> JSONValue {
        var root = original
        for spec in Self.hookSpecs {
            if commands(in: root, event: spec.event).contains(where: { Self.isOurs($0, sub: spec.sub) }) { continue }
            if root["hooks"] == nil {
                root.setValue(.object([]), forKey: "hooks")
                record.createdHooks = true
            }
            guard var hooks = root["hooks"], case .object = hooks else {
                throw ClaudeIntegrationError.unexpectedShape("hooks is not an object")
            }
            var groups: [JSONValue]
            if let existing = hooks[spec.event] {
                guard let array = existing.arrayElements else {
                    throw ClaudeIntegrationError.unexpectedShape("hooks.\(spec.event) is not an array")
                }
                groups = array
            } else {
                groups = []
                if !record.createdEvents.contains(spec.event) { record.createdEvents.append(spec.event) }
            }
            var group: [(String, JSONValue)] = []
            if let matcher = spec.matcher { group.append(("matcher", .string(matcher))) }
            group.append(("hooks", .array([.object([
                ("type", .string("command")),
                ("command", .string(hookCommand(spec.sub))),
                ("timeout", .number("5")),
            ])])))
            groups.append(.object(group))
            hooks.setValue(.array(groups), forKey: spec.event)
            root.setValue(hooks, forKey: "hooks")
        }
        return root
    }

    /// Removes every hook whose command satisfies `matches`. A group left empty is removed with
    /// it; an event left empty is removed too when `dropEmptyEvents` is nil or lists it.
    /// With `recording`, each removal is logged (with positions) so it can be restored.
    private func removeHooks(
        from original: JSONValue, record: inout Record, recording: Bool, dropEmptyEvents: Set<String>?,
        where matches: (String) -> Bool
    ) throws -> JSONValue {
        guard var rootPairs = original.objectPairs, let hi = rootPairs.firstIndex(where: { $0.0 == "hooks" }),
              var events = rootPairs[hi].1.objectPairs else { return original }
        var ei = 0
        while ei < events.count {
            let event = events[ei].0
            guard var groups = events[ei].1.arrayElements else { ei += 1; continue }
            var g = 0
            var eventDropped = false
            while g < groups.count {
                guard var groupPairs = groups[g].objectPairs,
                      let hk = groupPairs.firstIndex(where: { $0.0 == "hooks" }),
                      var hooks = groupPairs[hk].1.arrayElements else { g += 1; continue }
                var h = 0
                var groupRemoved = false
                while h < hooks.count {
                    guard let command = hooks[h]["command"]?.stringValue, matches(command) else { h += 1; continue }
                    let hookJSON = hooks[h]
                    var groupJSON: String?
                    if hooks.count == 1 {
                        // `hooks` may already have lost earlier matches, so rebuild the group from it.
                        var current = groupPairs
                        current[hk].1 = .array(hooks)
                        groupJSON = String(decoding: JSONValue.object(current).serialized(indent: 0), as: UTF8.self)
                    }
                    var eventIndex: Int?
                    if groupJSON != nil {
                        groups.remove(at: g)
                        groupRemoved = true
                        if groups.isEmpty, dropEmptyEvents.map({ $0.contains(event) }) ?? true {
                            eventIndex = ei
                            eventDropped = true
                        }
                    } else {
                        hooks.remove(at: h)
                    }
                    if recording {
                        record.removed.append(RemovedHook(
                            event: event, groupIndex: g, hookIndex: h,
                            hookJSON: String(decoding: hookJSON.serialized(indent: 0), as: UTF8.self),
                            groupJSON: groupJSON, eventIndex: eventIndex))
                    }
                    if groupRemoved { break }
                }
                if groupRemoved { if eventDropped { break } else { continue } }
                groupPairs[hk].1 = .array(hooks)
                groups[g] = .object(groupPairs)
                g += 1
            }
            if eventDropped {
                events.remove(at: ei)
            } else {
                events[ei].1 = .array(groups)
                ei += 1
            }
        }
        rootPairs[hi].1 = .object(events)
        return .object(rootPairs)
    }

    /// Puts back, newest first, what `removeHooks(recording: true)` took out.
    private func restoreRemoved(into original: JSONValue, record: inout Record) -> JSONValue {
        var root = original
        for removed in record.removed.reversed() {
            guard let hookValue = Self.parseCompact(removed.hookJSON) else { continue }
            if root["hooks"] == nil { root.setValue(.object([]), forKey: "hooks") }
            guard var hooks = root["hooks"], case .object(var events) = hooks else { continue }
            if let existing = hooks[removed.event]?.arrayElements {
                var groups = existing
                if let groupJSON = removed.groupJSON, let group = Self.parseCompact(groupJSON) {
                    groups.insert(group, at: min(removed.groupIndex, groups.count))
                } else if removed.groupIndex < groups.count, var group = groups[removed.groupIndex].objectPairs,
                          let hk = group.firstIndex(where: { $0.0 == "hooks" }), var inner = group[hk].1.arrayElements {
                    inner.insert(hookValue, at: min(removed.hookIndex, inner.count))
                    group[hk].1 = .array(inner)
                    groups[removed.groupIndex] = .object(group)
                } else {
                    groups.append(.object([("hooks", .array([hookValue]))]))
                }
                hooks.setValue(.array(groups), forKey: removed.event)
            } else {
                let group = removed.groupJSON.flatMap(Self.parseCompact) ?? .object([("hooks", .array([hookValue]))])
                events.insert((removed.event, .array([group])), at: min(removed.eventIndex ?? events.count, events.count))
                hooks = .object(events)
            }
            root.setValue(hooks, forKey: "hooks")
        }
        record.removed = []
        return root
    }

    private static func parseCompact(_ json: String) -> JSONValue? {
        try? JSONValue.parse(Data(json.utf8))
    }

    // MARK: - Records and backups

    struct RemovedHook: Codable, Equatable {
        var event: String
        var groupIndex: Int
        var hookIndex: Int
        var hookJSON: String
        /// Present when the removal also removed the (now empty) group.
        var groupJSON: String?
        /// Present when it also removed the (now empty) event; its position among the hook events.
        var eventIndex: Int?
    }

    struct Record: Codable, Equatable {
        var createdEnv = false
        var createdHooks = false
        var createdEvents: [String] = []
        var removed: [RemovedHook] = []

        var isEmpty: Bool { self == Record() }
    }

    private struct RecordFile: Codable {
        var version = 1
        var files: [String: Record] = [:]
    }

    private var recordKey: String { settingsURL.resolvingSymlinksInPath().path }

    private func loadRecords() -> [String: Record] {
        guard let data = try? Data(contentsOf: stateURL),
              let file = try? JSONDecoder().decode(RecordFile.self, from: data) else { return [:] }
        return file.files
    }

    private func saveRecords(_ records: [String: Record]) throws {
        if records.isEmpty {
            if FileManager.default.fileExists(atPath: stateURL.path) { try FileManager.default.removeItem(at: stateURL) }
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(RecordFile(files: records)).write(to: stateURL, options: .atomic)
    }

    private func backupURL(for target: URL) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let stamp = formatter.string(from: Date())
        let dir = target.deletingLastPathComponent()
        var url = dir.appending(path: "\(target.lastPathComponent).terminator-backup-\(stamp)")
        var n = 1
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appending(path: "\(target.lastPathComponent).terminator-backup-\(stamp)-\(n)")
            n += 1
        }
        return url
    }
}

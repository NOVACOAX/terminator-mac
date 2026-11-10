import Foundation

public enum ClaudeIntegrationError: Error, Equatable, Sendable, CustomStringConvertible {
    /// Another `CLAUDE_CODE_SHELL_PREFIX` is already set; it is never overwritten.
    case prefixConflict(existing: String)
    case unreadableSettings(String)
    case unexpectedShape(String)
    case replaceNeedsKeepAwake

    public var description: String {
        switch self {
        case .prefixConflict(let existing): "CLAUDE_CODE_SHELL_PREFIX is already set to \(existing)"
        case .unreadableSettings(let why): "Cannot read the Claude settings file: \(why)"
        case .unexpectedShape(let what): "Unexpected structure in the Claude settings file: \(what)"
        case .replaceNeedsKeepAwake: "Replacing caffeinate hooks only makes sense together with keep-awake"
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

    /// `$TERMINATOR_BIN_DIR` if set (for testing), else `~/.local/bin`.
    public static var defaultBinDir: URL {
        if let override = ProcessInfo.processInfo.environment["TERMINATOR_BIN_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return URL(fileURLWithPath: NSHomeDirectory()).appending(path: ".local/bin", directoryHint: .isDirectory)
    }

    public init(
        settingsURL: URL = ClaudeIntegration.defaultSettingsURL,
        binDir: URL = ClaudeIntegration.defaultBinDir,
        stateURL: URL = TerminatorPaths.home.appending(path: "claude-integration.json")
    ) {
        self.settingsURL = settingsURL
        self.binDir = binDir
        self.stateURL = stateURL
    }

    // MARK: - Public API

    public func status() -> Status {
        let doc: Document
        do { doc = try load() } catch {
            return Status(termPrefix: .off, keepAwake: .off, caffeinateHooks: [], problem: "\(error)")
        }
        return Status(
            termPrefix: termState(doc.root), keepAwake: keepAwakeState(doc.root),
            caffeinateHooks: foundCaffeinateHooks(doc.root), problem: nil)
    }

    public func preview(_ change: Change) throws -> (before: String, after: String) {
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
        try Data(render(newRoot, doc).utf8).write(to: target, options: .atomic)
        if let permissions { try? fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: target.path) }

        records[recordKey] = record.isEmpty ? nil : record
        saveRecords(records)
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

    private var prefixValue: String { binDir.appending(path: "term").path + " --claude-prefix" }

    private func hookCommand(_ sub: String) -> String {
        Self.shellQuoted(binDir.appending(path: "terminator-awake").path) + " " + sub
    }

    static func shellQuoted(_ s: String) -> String {
        let safe = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_@%+=:,./-")
        if !s.isEmpty, s.allSatisfy({ safe.contains($0) }) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// True for `<anything>/terminator-awake [sub]` (path possibly single-quoted).
    private static func isOurs(_ command: String, sub: String? = nil) -> Bool {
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
        guard exe.split(separator: "/").last == "terminator-awake" else { return false }
        let arg = rest.trimmingCharacters(in: .whitespaces)
        return sub.map { arg == $0 } ?? ["prompt", "activity", "stop", "end"].contains(arg)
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
        return s == prefixValue || s.hasSuffix("/term --claude-prefix") ? .on : .conflict(existing: s)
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

    private func saveRecords(_ records: [String: Record]) {
        if records.isEmpty {
            try? FileManager.default.removeItem(at: stateURL)
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encoder.encode(RecordFile(files: records)).write(to: stateURL, options: .atomic)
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

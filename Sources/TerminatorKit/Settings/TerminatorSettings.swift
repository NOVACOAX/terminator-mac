import Foundation

/// Which column the process tables are ordered by (largest first).
public enum SortKey: String, Codable, Sendable, CaseIterable {
    case memory, cpu
}

/// User-tunable settings, persisted as JSON. Missing keys fall back to defaults.
public struct TerminatorSettings: Codable, Sendable, Equatable {
    public var idleMinutes = 15.0
    public var lingeringCaffeinateMinutes = 30.0
    public var notificationsEnabled = true
    public var notifyCaffeinate = true
    public var notifyHeat = true
    public var heatSustainSeconds = 120.0
    public var refreshSeconds = 2.0
    public var launchAtLogin = false
    /// Set once the first-run setup screen has been shown and dismissed.
    public var setupCompleted = false
    /// Column the process tables are sorted by.
    public var sortBy = SortKey.memory

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = TerminatorSettings()
        idleMinutes = try c.decodeIfPresent(Double.self, forKey: .idleMinutes) ?? d.idleMinutes
        lingeringCaffeinateMinutes = try c.decodeIfPresent(Double.self, forKey: .lingeringCaffeinateMinutes)
            ?? d.lingeringCaffeinateMinutes
        notificationsEnabled = try c.decodeIfPresent(Bool.self, forKey: .notificationsEnabled)
            ?? d.notificationsEnabled
        notifyCaffeinate = try c.decodeIfPresent(Bool.self, forKey: .notifyCaffeinate) ?? d.notifyCaffeinate
        notifyHeat = try c.decodeIfPresent(Bool.self, forKey: .notifyHeat) ?? d.notifyHeat
        heatSustainSeconds = try c.decodeIfPresent(Double.self, forKey: .heatSustainSeconds)
            ?? d.heatSustainSeconds
        refreshSeconds = try c.decodeIfPresent(Double.self, forKey: .refreshSeconds) ?? d.refreshSeconds
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? d.launchAtLogin
        setupCompleted = try c.decodeIfPresent(Bool.self, forKey: .setupCompleted) ?? d.setupCompleted
        sortBy = (try? c.decodeIfPresent(SortKey.self, forKey: .sortBy)) ?? d.sortBy
    }

    /// Defaults on a missing or corrupt file.
    public static func load(from url: URL = TerminatorPaths.settingsFile) -> TerminatorSettings {
        guard let data = try? Data(contentsOf: url),
              let s = try? JSONDecoder().decode(TerminatorSettings.self, from: data) else {
            return TerminatorSettings()
        }
        return s
    }

    public func save(to url: URL = TerminatorPaths.settingsFile) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

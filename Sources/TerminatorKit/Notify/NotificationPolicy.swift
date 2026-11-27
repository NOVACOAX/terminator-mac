import Foundation

public enum CulpritAction: Sendable, Hashable {
    case kill(ProcessTarget)
    case closeTab(Int)
    case endCaffeinate(ProcessTarget)
}

/// The thing most likely to be heating the Mac, as chosen by the caller.
public struct Culprit: Sendable, Hashable {
    /// Stable per thing, e.g. a pid + start time or a browser tab id.
    public let key: String
    public let title: String
    public let action: CulpritAction
    /// Memory and CPU at the sample this culprit came from. Carried in the value (not looked up later) so a
    /// view showing it redraws when they change.
    public let memory: UInt64?
    public let cpu: Double?

    public init(key: String, title: String, action: CulpritAction, memory: UInt64? = nil, cpu: Double? = nil) {
        self.key = key
        self.title = title
        self.action = action
        self.memory = memory
        self.cpu = cpu
    }
}

public struct PendingNotification: Sendable, Equatable {
    public let issueKey: String
    public let title: String
    public let body: String
    public let actionTitle: String
    public let action: CulpritAction

    public init(issueKey: String, title: String, body: String, actionTitle: String, action: CulpritAction) {
        self.issueKey = issueKey
        self.title = title
        self.body = body
        self.actionTitle = actionTitle
        self.action = action
    }
}

/// Decides which notifications are due. Pure apart from its own memory: call `evaluate` on every
/// refresh. Each issue fires once and is re-armed only after it has cleared.
public struct NotificationPolicy: Sendable {
    public static let heatKey = "heat"

    private var hotSince: Date?
    private var fired: Set<String> = []

    public init() {}

    /// - Parameter lingeringCaffeinates: caffeinates not tied to a live Claude session (the caller
    ///   filters those out); only this list is considered.
    public mutating func evaluate(
        now: Date,
        thermal: ThermalStatus,
        topCulprit: Culprit?,
        lingeringCaffeinates: [(target: ProcessTarget, description: String, runningFor: TimeInterval)],
        settings: TerminatorSettings
    ) -> [PendingNotification] {
        // State tracking runs even when notifications are off, so turning them on mid-issue behaves
        // as if they had always been on.
        let isHot = thermal.state == .serious || thermal.state == .critical
        if isHot {
            if hotSince == nil { hotSince = now }
        } else {
            hotSince = nil
            fired.remove(Self.heatKey)
        }
        let present = Set(lingeringCaffeinates.map { Self.caffeinateKey($0.target) })
        fired = fired.filter { $0 == Self.heatKey || present.contains($0) }

        guard settings.notificationsEnabled else { return [] }
        var out: [PendingNotification] = []

        if settings.notifyHeat, isHot, let since = hotSince,
           now.timeIntervalSince(since) >= settings.heatSustainSeconds,
           !fired.contains(Self.heatKey), let culprit = topCulprit {
            fired.insert(Self.heatKey)
            let actionTitle: String
            if case .closeTab = culprit.action { actionTitle = "Close tab" } else { actionTitle = "Kill" }
            out.append(PendingNotification(
                issueKey: Self.heatKey, title: "Your Mac is running hot",
                body: "\(culprit.title) is using the most right now.",
                actionTitle: actionTitle, action: culprit.action))
        }

        if settings.notifyCaffeinate {
            for item in lingeringCaffeinates
            where item.runningFor >= settings.lingeringCaffeinateMinutes * 60 {
                let key = Self.caffeinateKey(item.target)
                guard fired.insert(key).inserted else { continue }
                let minutes = Int((item.runningFor / 60).rounded())
                out.append(PendingNotification(
                    issueKey: key, title: "Something is keeping your Mac awake",
                    body: "\(item.description) has kept it awake for \(minutes) minutes.",
                    actionTitle: "End it", action: .endCaffeinate(item.target)))
            }
        }
        return out
    }

    static func caffeinateKey(_ t: ProcessTarget) -> String {
        "caffeinate-\(t.pid)-\(Int(t.startTime.timeIntervalSince1970))"
    }
}

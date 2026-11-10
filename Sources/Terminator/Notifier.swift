import Foundation
import TerminatorKit
import UserNotifications

/// Delivers `PendingNotification`s and routes the action button back to the app.
/// Every method is a no-op when the process has no bundle identifier (`swift run`), because
/// `UNUserNotificationCenter` is unavailable there.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static var isAvailable: Bool { Bundle.main.bundleIdentifier != nil }

    /// Called on the main actor when the user presses the notification's action button.
    var onAction: ((CulpritAction) -> Void)?

    private var center: UNUserNotificationCenter? { Self.isAvailable ? .current() : nil }

    func activate() {
        guard let center else { return }
        center.delegate = self
        registerCategories(heatTitle: "Kill", caffeinateTitle: "End it")
    }

    /// Nil when notifications are unavailable in this process.
    func authorizationStatus() async -> UNAuthorizationStatus? {
        guard let center else { return nil }
        return await center.notificationSettings().authorizationStatus
    }

    @discardableResult
    func requestAuthorization() async -> Bool {
        guard let center else { return false }
        return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func deliver(_ n: PendingNotification) {
        guard let center else { return }
        let isHeat = n.issueKey == NotificationPolicy.heatKey
        // A category's action title is fixed at registration, so register it with this title first.
        registerCategories(heatTitle: isHeat ? n.actionTitle : nil, caffeinateTitle: isHeat ? nil : n.actionTitle)
        let content = UNMutableNotificationContent()
        content.title = n.title
        content.body = n.body
        content.sound = .default
        content.categoryIdentifier = isHeat ? Self.heatCategory : Self.caffeinateCategory
        content.userInfo = Self.encode(n.action)
        center.add(UNNotificationRequest(identifier: n.issueKey, content: content, trigger: nil))
    }

    /// A harmless notification so the user can see what they look like.
    func deliverTest() {
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = "Terminator notifications work"
        content.body = "You will see a message like this when your Mac runs hot."
        center.add(UNNotificationRequest(identifier: "test", content: content, trigger: nil))
    }

    // MARK: Categories

    static let heatCategory = "heat"
    static let caffeinateCategory = "caffeinate"
    private nonisolated static let actionId = "act"
    private var titles = (heat: "Kill", caffeinate: "End it")

    private func registerCategories(heatTitle: String?, caffeinateTitle: String?) {
        if let heatTitle { titles.heat = heatTitle }
        if let caffeinateTitle { titles.caffeinate = caffeinateTitle }
        func category(_ id: String, _ title: String) -> UNNotificationCategory {
            UNNotificationCategory(
                identifier: id, actions: [UNNotificationAction(identifier: Self.actionId, title: title, options: [])],
                intentIdentifiers: [])
        }
        center?.setNotificationCategories([
            category(Self.heatCategory, titles.heat), category(Self.caffeinateCategory, titles.caffeinate),
        ])
    }

    // MARK: Delegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == Self.actionId,
              let action = Self.decode(response.notification.request.content.userInfo) else { return }
        await MainActor.run { onAction?(action) }
    }

    // MARK: userInfo coding (so an action survives the app being relaunched by the click)

    nonisolated static func encode(_ action: CulpritAction) -> [String: Any] {
        switch action {
        case .kill(let t): ["kind": "kill", "pid": Int(t.pid), "start": t.startTime.timeIntervalSince1970]
        case .endCaffeinate(let t): ["kind": "caffeinate", "pid": Int(t.pid), "start": t.startTime.timeIntervalSince1970]
        case .closeTab(let id): ["kind": "tab", "tab": id]
        }
    }

    nonisolated static func decode(_ info: [AnyHashable: Any]) -> CulpritAction? {
        func target() -> ProcessTarget? {
            guard let pid = info["pid"] as? Int, let start = info["start"] as? Double else { return nil }
            return ProcessTarget(pid: Int32(pid), startTime: Date(timeIntervalSince1970: start))
        }
        switch info["kind"] as? String {
        case "kill": return target().map(CulpritAction.kill)
        case "caffeinate": return target().map(CulpritAction.endCaffeinate)
        case "tab": return (info["tab"] as? Int).map(CulpritAction.closeTab)
        default: return nil
        }
    }
}

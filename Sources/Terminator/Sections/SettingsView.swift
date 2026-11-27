import AppKit
import ServiceManagement
import SwiftUI
import TerminatorKit
import UserNotifications

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var claude = ClaudeIntegrationModel()
    @State private var cliInstalled = CLIInstaller.status().installed
    @State private var launchEnabled = SMAppService.mainApp.status == .enabled
    @State private var launchError: String?
    @State private var authorization: UNAuthorizationStatus?

    var body: some View {
        @Bindable var model = model
        SectionScaffold(title: "Settings") {
            Form {
                SwiftUI.Section("Notifications") {
                    Toggle("Show notifications", isOn: $model.settings.notificationsEnabled)
                    Toggle("When my Mac is running hot", isOn: $model.settings.notifyHeat)
                        .disabled(!model.settings.notificationsEnabled)
                    Toggle("When something keeps my Mac awake for too long", isOn: $model.settings.notifyCaffeinate)
                        .disabled(!model.settings.notificationsEnabled)
                    HStack {
                        Text(authorizationText).foregroundStyle(.secondary)
                        Spacer()
                        if authorization == .notDetermined {
                            Button("Allow…") {
                                Task {
                                    await model.notifier.requestAuthorization()
                                    authorization = await model.notifier.authorizationStatus()
                                }
                            }
                        } else if authorization != nil {
                            Button("Send a test") { model.notifier.deliverTest() }
                        }
                    }
                }

                SwiftUI.Section("Thresholds") {
                    Stepper(value: $model.settings.idleMinutes, in: 1...120, step: 1) {
                        LabeledContent("Claude idle before the Mac may sleep", value: "\(Int(model.settings.idleMinutes)) min")
                    }
                    Stepper(value: $model.settings.lingeringCaffeinateMinutes, in: 5...480, step: 5) {
                        LabeledContent("Warn about a lingering keep-awake after", value: "\(Int(model.settings.lingeringCaffeinateMinutes)) min")
                    }
                    Stepper(value: $model.settings.refreshSeconds, in: 1...10, step: 1) {
                        LabeledContent("Refresh every", value: "\(Int(model.settings.refreshSeconds)) s")
                    }
                }

                SwiftUI.Section("General") {
                    Toggle("Launch at login", isOn: Binding(get: { launchEnabled }, set: { setLaunchAtLogin($0) }))
                    if let launchError { Text(launchError).font(.caption).foregroundStyle(.red) }
                }

                if claude.isPresent {
                    SwiftUI.Section("Claude Code") {
                        ClaudeIntegrationPanel(claude: claude, cliInstalled: cliInstalled)
                    }
                }

                SwiftUI.Section("Chrome extension") {
                    ExtensionStatus(chrome: model.chrome)
                }

                SwiftUI.Section {
                    Button("Run setup again") {
                        openWindow(id: "setup")
                        NSApp.activate(ignoringOtherApps: true)
                    }
                }
            }
            .formStyle(.grouped)
        }
        .task {
            authorization = await model.notifier.authorizationStatus()
            cliInstalled = CLIInstaller.status().installed
        }
    }

    private var authorizationText: String {
        switch authorization {
        case nil: "Notifications are not available outside the app bundle."
        case .notDetermined?: "macOS has not been asked yet."
        case .denied?: "Turned off for Terminator in System Settings."
        default: "Allowed by macOS."
        }
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            launchError = nil
        } catch {
            launchError = "Could not change this: \(error.localizedDescription)"
        }
        launchEnabled = SMAppService.mainApp.status == .enabled
        model.settings.launchAtLogin = launchEnabled
    }
}

private struct ExtensionStatus: View {
    @ObservedObject var chrome: ChromeBridge

    var body: some View {
        HStack {
            ConnectionBadge(chrome: chrome)
            if let v = chrome.extensionVersion, chrome.connected {
                Text("version \(v)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Copy folder path") { ExtensionFolder.copyPath() }
                .disabled(ExtensionFolder.url == nil)
            Button("Show in Finder") { ExtensionFolder.reveal() }
                .disabled(ExtensionFolder.url == nil)
        }
        if !chrome.connected {
            Text("In Chrome: open chrome://extensions, turn on Developer mode, click Load unpacked, press ⌘⇧G, paste the folder path and press Return. Repeat in each browser profile.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

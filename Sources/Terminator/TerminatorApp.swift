import AppKit
import SwiftUI
import TerminatorKit

/// Owns the model so that app-level events (re-opening the app) can reach it.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    /// After an app update, refresh the `term` / `terminator-awake` copies Claude's settings point at, so
    /// they match the new bundle. Never installs copies the user did not ask for.
    func applicationDidFinishLaunching(_ notification: Notification) {
        let installer = CLIInstaller.installer
        Task.detached(priority: .utility) { installer.refreshIfStale() }
        ExtensionFolder.refreshAtLaunch()
    }

    /// Opening Terminator again (Finder, `open`, Spotlight) shows the main window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        model.windowRequests += 1
        return true
    }
}

@main
struct TerminatorApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarView()
                .environment(delegate.model)
        } label: {
            MenuBarLabel()
                .environment(delegate.model)
        }
        .menuBarExtraStyle(.window)

        Window("Terminator", id: "main") {
            MainWindow()
                .environment(delegate.model)
                .frame(minWidth: 860, minHeight: 520)
        }
        .defaultSize(width: 1040, height: 680)
        .defaultLaunchBehavior(.suppressed)

        Window("Set up Terminator", id: "setup") {
            SetupView()
                .environment(delegate.model)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
    }
}

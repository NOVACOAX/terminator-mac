import AppKit
import Observation
import SwiftUI
import TerminatorKit
import UserNotifications

/// The Chrome extension the user loads with "Load unpacked". Finder will not select a file inside an app
/// package and Chrome's folder picker cannot open one, so the bundled copy is mirrored to a normal folder
/// (`~/Library/Application Support/Terminator/Chrome Extension`), which also survives moving the app.
enum ExtensionFolder {
    /// `Contents/Resources/extension` in the app bundle; nil in dev builds that do not include it.
    static var bundled: URL? {
        guard let url = Bundle.main.resourceURL?.appending(path: "extension", directoryHint: .isDirectory),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// Where the user's browsers load the extension from.
    static var installed: URL { TerminatorPaths.home.appending(path: "Chrome Extension", directoryHint: .isDirectory) }

    /// The folder to load, or nil when this build has no extension.
    static var url: URL? { bundled == nil ? nil : installed }

    /// Copies the bundled extension to `installed` when it is missing or differs. Returns the folder.
    @discardableResult
    static func sync() throws -> URL? {
        guard let source = bundled else { return nil }
        try DirectoryMirror.sync(from: source, to: installed)
        return installed
    }

    /// App launch: an updated app refreshes a folder the user already loaded (Chrome picks the change up when
    /// the extension is reloaded). Never creates the folder by itself.
    static func refreshAtLaunch() {
        guard FileManager.default.fileExists(atPath: installed.path) else { return }
        _ = try? sync()
    }

    static func reveal() {
        guard let url = try? sync() else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// For Chrome's "Load unpacked" dialog: press ⌘⇧G there and paste.
    static func copyPath() {
        guard let url = try? sync() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.path, forType: .string)
    }
}

/// Live state of the first-run steps.
@MainActor @Observable
final class SetupModel {
    var notificationStatus: UNAuthorizationStatus?
    var cli = CLIInstaller.status()
    var shellPath: String?
    var cliError: String?
    var skipped: Set<Int> = []

    func refresh(notifier: Notifier) async {
        notificationStatus = await notifier.authorizationStatus()
        cli = CLIInstaller.status(path: shellPath)
    }

    func loadShellPath() async {
        shellPath = await CLIInstaller.loginShellPath()
        cli = CLIInstaller.status(path: shellPath)
    }

    func install() {
        do {
            try CLIInstaller.install()
            cliError = nil
        } catch {
            cliError = "\(error)"
        }
        cli = CLIInstaller.status(path: shellPath)
    }

    func uninstall() {
        CLIInstaller.uninstall()
        cli = CLIInstaller.status(path: shellPath)
    }
}

struct SetupView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var setup = SetupModel()
    @State private var claude = ClaudeIntegrationModel()

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    notificationsStep
                    cliStep
                    if claude.isPresent { claudeStep }
                    chromeStep
                }
                .padding(20)
            }
            Divider()
            HStack {
                Text("Every step is optional. You can change all of this later in Settings.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 600, height: 720)
        .task { await setup.refresh(notifier: model.notifier) }
        .task { await setup.loadShellPath() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await setup.refresh(notifier: model.notifier) }
        }
        .onDisappear { model.completeSetup() }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text("Set up Terminator").font(.title.weight(.semibold))
                Text("See what is heating your Mac, and stop it.").foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Steps

    private var notificationsStep: some View {
        StepCard(number: 1, title: "Notifications", state: notificationState, setup: setup) {
            Text("Get a message when your Mac runs hot or something keeps it awake, with a button to deal with it.")
            switch setup.notificationStatus {
            case nil:
                Text("Not available when Terminator is run outside its app bundle.").foregroundStyle(.secondary)
            case .notDetermined?:
                Button("Allow notifications") {
                    Task {
                        await model.notifier.requestAuthorization()
                        await setup.refresh(notifier: model.notifier)
                    }
                }
            case .denied?:
                Text("Notifications are turned off for Terminator in System Settings.").foregroundStyle(.secondary)
                Button("Open Notification settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
            default:
                Button("Send a test notification") { model.notifier.deliverTest() }
            }
        }
    }

    private var notificationState: StepState {
        switch setup.notificationStatus {
        case .authorized?, .provisional?, .ephemeral?: .done("Allowed")
        case .denied?: .todo("Turned off")
        default: .todo("Not set up")
        }
    }

    private var cliStep: some View {
        StepCard(number: 2, title: "Command-line tool", state: setup.cli.complete ? .done("Installed") : .todo("Not installed"), setup: setup) {
            Text("Installs `term` and `terminator-awake` for Claude Code and links them into ~/.local/bin for Terminal. Claude uses a copy kept in Terminator's own folder, so moving the app later is fine.")
            if !CLIInstaller.isAvailable {
                Text("Not available in this build of Terminator.").foregroundStyle(.secondary)
            } else if setup.cli.complete {
                Button("Remove") { setup.uninstall() }
            } else {
                Button("Install") { setup.install() }
            }
            if let error = setup.cliError { Text(error).foregroundStyle(.red).font(.callout) }
            if setup.cli.linked && !setup.cli.binDirOnPath && setup.shellPath != nil {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Terminal cannot find ~/.local/bin yet. Add this line to your ~/.zshrc (Terminator never edits your shell files):")
                        .font(.callout)
                    HStack {
                        Text(CLIInstaller.pathHint)
                            .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                        Spacer()
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(CLIInstaller.pathHint, forType: .string)
                        }
                    }
                    .padding(8)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
    }

    private var claudeStep: some View {
        let on = claude.status.termPrefix == .on || claude.status.keepAwake == .on
        return StepCard(number: 3, title: "Claude Code", state: on ? .done("On") : .todo("Off"), setup: setup) {
            Text("Two optional changes to Claude Code's settings. A backup is made before anything is written.")
            ClaudeIntegrationPanel(claude: claude, cliInstalled: setup.cli.installed)
        }
    }

    private var chromeStep: some View {
        StepCard(number: 4, title: "Chrome extension", state: chromeState, setup: setup) {
            ExtensionInstructions(chrome: model.chrome)
        }
    }

    private var chromeState: StepState {
        model.chrome.connected ? .done("Connected") : .todo("Not connected")
    }
}

enum StepState {
    case done(String)
    case todo(String)
}

struct StepCard<Content: View>: View {
    let number: Int
    let title: String
    let state: StepState
    var setup: SetupModel
    @ViewBuilder var content: Content

    var body: some View {
        let skipped = setup.skipped.contains(number)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(number)").font(.headline).frame(width: 24, height: 24)
                    .background(Circle().fill(.quaternary))
                Text(title).font(.headline)
                Spacer()
                statusLabel(skipped: skipped)
                if case .todo = state {
                    Button(skipped ? "Undo skip" : "Skip") {
                        if skipped { setup.skipped.remove(number) } else { setup.skipped.insert(number) }
                    }
                    .controlSize(.small)
                }
            }
            if !skipped {
                VStack(alignment: .leading, spacing: 8) { content }
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder private func statusLabel(skipped: Bool) -> some View {
        switch state {
        case .done(let text):
            Label(text, systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.callout)
        case .todo(let text):
            Text(skipped ? "Skipped" : text).foregroundStyle(.secondary).font(.callout)
        }
    }
}

/// The numbered Chrome steps and the live connection status. Used by Setup and Settings.
struct ExtensionInstructions: View {
    @ObservedObject var chrome: ChromeBridge

    var body: some View {
        Text("The extension lets Terminator see and close individual tabs. It runs only on this Mac.")
        VStack(alignment: .leading, spacing: 4) {
            Text("1. Open chrome://extensions in Chrome")
            Text("2. Turn on Developer mode (top right)")
            Text("3. Click Load unpacked, press ⌘⇧G, paste the folder path and press Return")
            Text("4. Repeat in each browser profile you use")
        }
        .font(.callout)
        HStack {
            Button("Copy folder path") { ExtensionFolder.copyPath() }
                .disabled(ExtensionFolder.url == nil)
            Button("Show in Finder") { ExtensionFolder.reveal() }
                .disabled(ExtensionFolder.url == nil)
            if ExtensionFolder.url == nil {
                Text("Not included in this build.").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            ConnectionBadge(chrome: chrome)
        }
    }
}

struct ConnectionBadge: View {
    @ObservedObject var chrome: ChromeBridge

    var body: some View {
        if chrome.connected {
            Label("Connected ✓", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        } else {
            Label("Waiting for the extension", systemImage: "circle.dotted").foregroundStyle(.secondary)
        }
    }
}

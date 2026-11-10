import AppKit
import SwiftUI
import TerminatorKit

struct MainWindow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(Section.allCases, selection: $model.selectedSection) { section in
                NavigationLink(value: section) {
                    Label(model.sidebarTitle(section), systemImage: section.symbol)
                        .badge(model.sidebarBadge(section))
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 260)
        } detail: {
            SectionRouter(section: model.selectedSection)
        }
        .navigationTitle("Terminator")
        .background(WindowVisibilityReader { model.windowVisible = $0 })
    }
}

struct SectionRouter: View {
    let section: Section

    var body: some View {
        switch section {
        case .overview: OverviewView()
        case .settings: SettingsView()
        default: SectionPlaceholder(section: section)
        }
    }
}

struct SectionPlaceholder: View {
    @Environment(AppModel.self) private var model
    let section: Section

    var body: some View {
        EmptyState(symbol: section.symbol, title: model.sidebarTitle(section), message: "Coming soon.")
    }
}

extension Section {
    var symbol: String {
        switch self {
        case .overview: "gauge.with.dots.needle.50percent"
        case .chrome: "globe"
        case .vscode: "chevron.left.forwardslash.chevron.right"
        case .claude: "sparkles"
        case .ports: "network"
        case .sleep: "cup.and.saucer"
        case .runs: "play.rectangle"
        case .other: "square.stack.3d.up"
        case .settings: "gearshape"
        }
    }
}

extension AppModel {
    /// Sections are named after the real app when only one is running (Cursor, Brave Browser...).
    func sidebarTitle(_ section: Section) -> String {
        switch section {
        case .overview: "Overview"
        case .chrome: familyAppName(.chrome) ?? "Chrome"
        case .vscode: familyAppName(.vscode) ?? "VS Code"
        case .claude: "Claude"
        case .ports: "Ports"
        case .sleep: "Sleep"
        case .runs: "Runs"
        case .other: "Everything else"
        case .settings: "Settings"
        }
    }

    func familyAppName(_ family: AppFamily) -> String? {
        let names = Set(processes(in: family).map(\.appName))
        return names.count == 1 ? names.first : nil
    }

    func sidebarBadge(_ section: Section) -> Int {
        switch section {
        case .sleep: sleepBlockerCount
        case .runs: runs.count
        case .ports: ports.count
        default: 0
        }
    }
}

/// Reports whether the hosting window is actually on screen (not closed, minimised or fully covered).
struct WindowVisibilityReader: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: TrackingView, context: Context) {
        view.onChange = onChange
    }

    static func dismantleNSView(_ view: TrackingView, coordinator: ()) {
        view.stopObserving()
        view.onChange?(false)
    }

    final class TrackingView: NSView {
        var onChange: ((Bool) -> Void)?
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopObserving()
            guard let window else {
                onChange?(false)
                return
            }
            let center = NotificationCenter.default
            let names: [Notification.Name] = [
                NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification,
            ]
            for name in names {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] note in
                    let closing = note.name == NSWindow.willCloseNotification
                    MainActor.assumeIsolated { self?.report(closing: closing) }
                })
            }
            report(closing: false)
        }

        func stopObserving() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
        }

        private func report(closing: Bool) {
            guard let window, !closing else {
                onChange?(false)
                return
            }
            onChange?(window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible))
        }
    }
}

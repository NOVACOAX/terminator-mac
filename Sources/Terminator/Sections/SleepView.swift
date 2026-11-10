import SwiftUI
import TerminatorKit

struct SleepView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let caffeinatePids = Set(model.caffeinates.map { $0.process.pid })
        let others = model.assertions.filter { $0.isNotable && !caffeinatePids.contains($0.pid) }
        let system = model.assertions.filter { !$0.isNotable }
        let now = Date()
        SectionScaffold(
            title: "Sleep",
            subtitle: model.sleepBlockerCount == 0
                ? "Nothing is keeping your Mac awake" : "\(model.sleepBlockerCount) thing\(model.sleepBlockerCount == 1 ? " is" : "s are") keeping your Mac awake"
        ) {
            if model.assertions.isEmpty && model.caffeinates.isEmpty {
                EmptyState(symbol: "cup.and.saucer", title: "Nothing is holding sleep", message: "Your Mac can sleep when it is idle.")
            } else {
                List {
                    if !model.caffeinates.isEmpty {
                        SwiftUI.Section {
                            ForEach(model.caffeinates, id: \.process.pid) { item in
                                MetricRow(
                                    symbol: "cup.and.saucer.fill", tint: .orange, title: item.args.plainDescription,
                                    subtitle: "\(originLine(item.origin)) · running \(Format.duration(now.timeIntervalSince(item.process.startTime)))"
                                ) {
                                    KillButton(
                                        target: ProcessTarget(pid: item.process.pid, startTime: item.process.startTime), role: .other,
                                        permission: model.permission(for: item.process), title: "End", name: "this caffeinate")
                                }
                            }
                        } header: {
                            GroupHeader(title: "Caffeinate", subtitle: "Commands that keep the Mac awake on purpose")
                        }
                    }
                    if !others.isEmpty {
                        SwiftUI.Section {
                            ForEach(others) { a in
                                let owner = model.displayName(ofPid: a.pid, fallback: a.processName)
                                MetricRow(
                                    symbol: "app.badge", tint: .orange, title: owner,
                                    subtitle: [Self.plainType(a.type), a.details ?? (a.name.isEmpty ? nil : a.name), a.since.map { "for \(Format.duration(now.timeIntervalSince($0)))" }]
                                        .compactMap { $0 }.joined(separator: " · ")
                                ) {
                                    if let p = model.processIndex[a.pid] {
                                        KillButton(target: p.target, role: p.role, permission: model.permission(for: p), title: "Quit", name: owner)
                                    }
                                }
                            }
                        } header: {
                            GroupHeader(title: "Apps and programs", subtitle: "Holding your Mac awake")
                        }
                    }
                    if !system.isEmpty {
                        SwiftUI.Section {
                            ForEach(system) { a in
                                MetricRow(
                                    symbol: "gearshape", title: a.processName,
                                    subtitle: [Self.plainType(a.type), a.name.isEmpty ? nil : a.name].compactMap { $0 }.joined(separator: " · "),
                                    dimmed: true
                                ) { EmptyView() }
                            }
                        } header: {
                            GroupHeader(title: "macOS itself", subtitle: "Normal system activity, nothing to act on")
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private func originLine(_ origin: CaffeinateOrigin) -> String {
        switch origin {
        case .claudeSession(let state, let alive, let idle):
            var parts = ["Claude sleep hook", "session in \(Format.path(state.cwd))"]
            if let name = Format.originName(state.origin) { parts.append(name) }
            parts.append(alive ? "idle \(Format.duration(idle))" : "session has ended")
            return parts.joined(separator: " · ")
        case .parent(let p):
            return "Started by \(p.name)"
        case .orphaned:
            return "Orphaned — whoever started it has exited"
        }
    }

    static func plainType(_ type: String) -> String {
        switch type {
        case "PreventUserIdleSystemSleep", "NoIdleSleepAssertion": "Keeps the Mac awake while idle"
        case "PreventSystemSleep": "Keeps the Mac awake, even with the lid closed"
        case "PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion": "Keeps the screen on"
        case "PreventDiskIdle": "Keeps the disk spinning"
        case "NetworkClientActive": "Network activity"
        case "BackgroundTask": "Background task"
        case "ApplePushServiceTask": "Push notifications"
        default: type
        }
    }
}

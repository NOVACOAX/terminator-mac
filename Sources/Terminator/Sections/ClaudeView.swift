import SwiftUI
import TerminatorKit

struct ClaudeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let all = model.processes(in: .claude)
        let isNativeHost: (ClassifiedProcess) -> Bool = { $0.snapshot.arguments.contains("--chrome-native-host") }
        let sessions = model.ordered(
            all.filter { if case .claudeCodeSession = $0.role { !isNativeHost($0) } else { false } }
                .sorted { $0.snapshot.startTime < $1.snapshot.startTime },
            by: { [$0] + (model.members[$0.id] ?? []) })
        let app = all.filter {
            switch $0.role {
            case .claudeDesktopMain, .claudeDesktopHelper, .claudeDesktopMCP: true
            case .claudeCodeSession: isNativeHost($0)
            default: false
            }
        }
        let appIds = Set(app.map(\.id))
        let appRoots = model.ordered(app.filter { $0.parentGroupPid.map { !appIds.contains($0) } ?? true })
        let appTotal = app + app.flatMap { model.members[$0.id] ?? [] }.filter { !appIds.contains($0.id) }

        SectionScaffold(
            title: "Claude",
            subtitle: all.isEmpty ? nil : "\(Format.bytes(all.totalFootprint)) in \(all.count) processes · \(sessions.count) Claude Code session\(sessions.count == 1 ? "" : "s")"
        ) {
            if all.isEmpty {
                EmptyState(symbol: "sparkles", title: "Claude is not running")
            } else {
                ColumnHeader()
                List {
                    if !app.isEmpty {
                        SwiftUI.Section {
                            ProcessTreeRows(roots: appRoots)
                        } header: {
                            GroupHeader(title: "Claude app", subtitle: "Main process, helpers and tool servers", memory: appTotal.totalFootprint, cpu: appTotal.totalCPU)
                        }
                    }
                    ForEach(sessions) { session in
                        let kids = model.ordered(model.members[session.id] ?? [])
                        let everything = [session] + kids
                        SwiftUI.Section {
                            ProcessRow(
                                process: session, title: "Session process", subtitle: sessionSubtitle(session),
                                extra: awakeStatus(session))
                            ForEach(kids) { ProcessRow(process: $0, indent: 1) }
                        } header: {
                            GroupHeader(title: title(session), subtitle: Format.path(session.snapshot.cwd), memory: everything.totalFootprint, cpu: everything.totalCPU)
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private func title(_ session: ClassifiedProcess) -> String {
        guard case .claudeCodeSession(let origin) = session.role else { return session.displayName }
        return "\(session.displayName) · \(Format.originName(origin))"
    }

    private func sessionSubtitle(_ session: ClassifiedProcess) -> String {
        "The Claude Code process. Ending it ends the session"
    }

    /// What this session's sleep hook is doing, from `SleepStateStore`.
    private func awakeStatus(_ session: ClassifiedProcess) -> String {
        guard let state = model.sleepStates.first(where: { $0.claudePid == session.id }) else {
            return "no keep-awake hook"
        }
        if let pid = state.caffeinatePid, model.caffeinates.contains(where: { $0.process.pid == pid }) {
            return "keeping your Mac awake"
        }
        return state.turnActive ? "working, not holding sleep" : "idle, not holding sleep"
    }
}

import SwiftUI
import TerminatorKit

struct RunsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let newest = model.visibleRuns.sorted { $0.startedAt > $1.startedAt }
        let live = newest.filter { $0.endedAt == nil }
        let runs = live.map { ($0, model.processes(forRun: $0)) }
            .sorted { model.comesFirst(memory: $0.1.totalFootprint, cpu: $0.1.totalCPU, before: $1.1.totalFootprint, cpu: $1.1.totalCPU) }
            .map(\.0) + newest.filter { $0.endedAt != nil }
        SectionScaffold(
            title: "Runs",
            subtitle: runs.isEmpty ? nil : "Commands started with `term`, by you or by Claude"
        ) {
            if runs.isEmpty {
                EmptyState(
                    symbol: "play.rectangle", title: "Nothing is running under term",
                    message: "Start a command with `term` (for example `term npm run dev`) and its output appears here.")
            } else {
                ColumnHeader(name: "Command")
                List(runs) { RunRow(run: $0) }
                    .listStyle(.inset)
            }
        }
        .environment(\.actionColumnWidth, 230)
    }
}

private struct RunRow: View {
    @Environment(AppModel.self) private var model
    let run: RunRecord
    @State private var expanded = false

    var body: some View {
        let procs = model.processes(forRun: run)
        let main = (run.childPid ?? run.termPid)
        VStack(alignment: .leading, spacing: 6) {
            MetricRow(
                symbol: "play.rectangle", tint: run.endedAt == nil ? .green : .secondary,
                title: Format.middle(run.command.joined(separator: " "), limit: 90), subtitle: subtitle,
                memory: run.endedAt == nil ? procs.totalFootprint : nil, cpu: run.endedAt == nil ? procs.totalCPU : nil
            ) {
                HStack(spacing: 8) {
                    if let ended = run.endedAt {
                        Text("Finished (exit \(run.exitCode.map(String.init) ?? "?"))").font(.callout).foregroundStyle(.secondary)
                        Text(Format.duration(ended.timeIntervalSince(run.startedAt))).font(.caption).foregroundStyle(.tertiary)
                    } else {
                        Text(run.startedAt, style: .timer).monospacedDigit().font(.callout).foregroundStyle(.secondary)
                        if let p = model.processIndex[main] {
                            KillButton(target: p.target, role: .other, permission: model.permission(for: p), name: "this command")
                        }
                    }
                    Button {
                        expanded.toggle()
                    } label: {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right").frame(width: 14)
                    }
                    .buttonStyle(.borderless)
                    .help(expanded ? "Hide output" : "Show output")
                }
            }
            if expanded {
                LogView(url: RunStore().outputURL(id: run.id))
                    .frame(height: 200)
                    .padding(.leading, 30)
            }
        }
    }

    private var subtitle: String {
        var parts = [Format.path(run.cwd)]
        switch run.source {
        case .claude:
            let folder = model.sleepStates.first { $0.sessionId == run.sessionId }?.cwd
                ?? run.claudePid.flatMap { model.processIndex[$0]?.snapshot.cwd }
            parts.append("Claude" + (folder.map { " — \(Format.path($0))" } ?? ""))
        case .user:
            parts.append("You — " + (Launcher.terminalName(pid: run.termPid, in: model) ?? "terminal"))
        }
        return parts.joined(separator: " · ")
    }
}

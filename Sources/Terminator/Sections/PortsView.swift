import SwiftUI
import TerminatorKit

private struct PortRow: Identifiable {
    let port: ListeningPort
    let process: ClassifiedProcess?
    let launcher: String
    let connectionCount: Int
    var id: String { port.id }
}

struct PortsView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: String?

    var body: some View {
        let rows = makeRows()
        let selected = rows.first { $0.id == selection }
        SectionScaffold(
            title: "Ports",
            subtitle: rows.isEmpty ? nil : "\(rows.count) listening · \(rows.filter { !$0.port.isLocalOnly }.count) reachable from other devices"
        ) {
            if !model.portsScanned {
                ProgressView("Scanning…").controlSize(.small)
            } else if rows.isEmpty {
                EmptyState(symbol: "network", title: "Nothing is listening", message: "Servers that wait for connections on a port show up here.")
            } else {
                VSplitView {
                    table(rows)
                        .frame(minHeight: 160)
                    if let selected {
                        PortDetail(row: selected).environment(model).frame(minHeight: 200, idealHeight: 280)
                    }
                }
            }
        }
    }

    private func table(_ rows: [PortRow]) -> some View {
        let now = Date()
        return Table(rows, selection: $selection) {
            TableColumn("Port") { row in
                HStack(spacing: 6) {
                    Text(verbatim: ":\(row.port.port)").fontWeight(.semibold).monospacedDigit()
                    Text(row.port.proto.rawValue.uppercased()).font(.caption2).foregroundStyle(.secondary)
                    Text(row.port.isLocalOnly ? "local" : "open")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(row.port.isLocalOnly ? Color.green.opacity(0.18) : Color.orange.opacity(0.22), in: Capsule())
                        .help(row.port.isLocalOnly
                            ? "Only programs on this Mac can connect" : "Other devices on your network can connect to this")
                }
            }
            .width(min: 110, ideal: 130)
            TableColumn("Process") { row in
                VStack(alignment: .leading, spacing: 0) {
                    Text(row.process?.displayName ?? "pid \(row.port.pid)").lineLimit(1)
                    Text(row.process.map { Describe.commandLine($0.snapshot) } ?? "")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            .width(min: 140, ideal: 200)
            TableColumn("Folder") { row in
                Text(row.process?.snapshot.cwd == "/" ? "" : Format.path(row.process?.snapshot.cwd)).lineLimit(1).truncationMode(.head).foregroundStyle(.secondary)
            }
            .width(min: 70, ideal: 110)
            TableColumn("Started by") { row in
                Text(row.launcher).lineLimit(1).truncationMode(.middle)
            }
            .width(min: 80, ideal: 120)
            TableColumn("Uptime") { row in
                Text(row.process.map { Format.duration(now.timeIntervalSince($0.snapshot.startTime)) } ?? "")
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            .width(min: 50, ideal: 60)
            TableColumn("CPU") { row in
                Text(row.process.map { Format.cpu($0.cpu) } ?? "").monospacedDigit().foregroundStyle(.secondary)
            }
            .width(min: 36, ideal: 45)
            TableColumn("Memory") { row in
                Text(row.process.map { Format.bytes($0.footprint) } ?? "").monospacedDigit().foregroundStyle(.secondary)
            }
            .width(min: 56, ideal: 65)
            TableColumn("↓ / ↑") { row in
                if let bytes = model.netBytes[row.port.pid] {
                    Text("\(Format.bytes(bytes.0)) / \(Format.bytes(bytes.1))").monospacedDigit().font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("–").foregroundStyle(.tertiary)
                }
            }
            .width(min: 80, ideal: 100)
            TableColumn("Conns") { row in
                Text("\(row.connectionCount)").monospacedDigit().foregroundStyle(.secondary)
            }
            .width(min: 36, ideal: 45)
            TableColumn("") { row in
                if let p = row.process {
                    // Table cells on macOS are hosted separately, so hand the model over explicitly.
                    KillButton(target: p.target, role: p.role, permission: model.permission(for: p), name: p.displayName)
                        .environment(model)
                }
            }
            .width(min: 80, ideal: 90)
        }
    }

    private func makeRows() -> [PortRow] {
        var counts: [String: Int] = [:]
        for c in model.connections { counts["\(c.pid)-\(c.localPort)", default: 0] += 1 }
        // One row per pid/protocol/port: a socket bound on both IPv4 and IPv6 is still one port.
        var merged: [String: ListeningPort] = [:]
        for p in model.ports {
            let key = "\(p.pid)-\(p.proto.rawValue)-\(p.port)"
            if let old = merged[key], !old.isLocalOnly { continue }
            merged[key] = p
        }
        return merged.values
            .sorted { ($0.port, $0.proto.rawValue) < ($1.port, $1.proto.rawValue) }
            .map { port in
                PortRow(
                    port: port, process: model.processIndex[port.pid], launcher: Launcher.describe(pid: port.pid, in: model),
                    connectionCount: counts["\(port.pid)-\(port.port)"] ?? 0)
            }
    }
}

private struct PortDetail: View {
    @Environment(AppModel.self) private var model
    let row: PortRow

    var body: some View {
        let connections = model.connections.filter { $0.pid == row.port.pid && $0.localPort == row.port.port }
        let source = LogSourceResolver.resolve(pid: row.port.pid, runs: model.runs, model: model)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(verbatim: ":\(row.port.port) · \(row.process?.displayName ?? "pid \(row.port.pid)")").font(.headline)
                Text("pid \(row.port.pid) · \(row.port.address)").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            GroupBox("Connections (\(connections.count))") {
                if connections.isEmpty {
                    Text("Nobody is connected right now.").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(connections.enumerated()), id: \.offset) { _, c in
                                HStack {
                                    Text(verbatim: "\(c.remoteAddress):\(c.remotePort)").monospacedDigit()
                                    Spacer()
                                    Text(c.state.lowercased()).foregroundStyle(.secondary)
                                }
                                .font(.callout)
                            }
                        }
                    }
                    .frame(maxHeight: 80)
                }
            }
            Text(sourceCaption(source)).font(.caption).foregroundStyle(.secondary)
            SourceLogView(source: source)
        }
        .padding(12)
    }

    private func sourceCaption(_ source: LogSource) -> String {
        switch source {
        case .run: "Output from the `term` run that started it"
        case .file(let url): "Output file: \(Format.path(url.path))"
        case .unifiedLog: "System log entries for this process"
        }
    }
}

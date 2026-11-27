import SwiftUI
import TerminatorKit

struct OverviewView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                statusStrip
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 14)], spacing: 14) {
                    ForEach(cards, id: \.section) { card in
                        OverviewCardView(card: card) { model.selectedSection = card.section }
                    }
                }
            }
            .padding(20)
        }
        .navigationTitle("Overview")
    }

    // MARK: Status strip

    private var statusStrip: some View {
        HStack(alignment: .top, spacing: 14) {
            StatTile(
                title: "Heat", value: model.thermal.label,
                detail: temperatureDetail,
                tint: thermalColor)
            StatTile(
                title: "CPU", value: Format.cpu(model.system.cpuPercent),
                detail: "All cores", tint: model.system.cpuPercent > 80 ? .orange : .blue,
                fraction: model.system.cpuPercent / 100)
            StatTile(
                title: "Memory", value: Format.bytes(model.system.memoryUsed),
                detail: "of \(Format.bytes(model.system.memoryTotal)) · pressure \(model.system.pressure.label.lowercased())",
                tint: model.system.pressure == .normal ? .blue : .orange,
                fraction: Double(model.system.memoryUsed) / Double(max(model.system.memoryTotal, 1)))
            if let gpu = model.gpu {
                StatTile(
                    title: "GPU", value: String(format: "%.0f%%", gpu.utilization),
                    detail: gpuDetail(gpu), tint: gpu.utilization > 80 ? .orange : .blue,
                    fraction: gpu.utilization / 100)
            }
        }
    }

    /// "CPU 82 °C hottest · 70 °C avg": the hottest die sensor is what other monitors show.
    private var temperatureDetail: String {
        guard let hottest = model.thermal.cpuTemperatureC else { return "Thermal state" }
        var text = String(format: "CPU %.0f °C hottest", hottest)
        if let average = model.thermal.cpuAverageC { text += String(format: " · %.0f °C avg", average) }
        return text
    }

    private func gpuDetail(_ gpu: GPUStatus) -> String {
        var parts: [String] = []
        if let cores = gpu.cores { parts.append("\(cores) cores") }
        if let memory = gpu.memoryInUse { parts.append("\(Format.bytes(memory)) in use") }
        if let renderer = gpu.renderer, let tiler = gpu.tiler {
            parts.append(String(format: "render %.0f%% · tile %.0f%%", renderer, tiler))
        }
        return parts.isEmpty ? (gpu.model ?? "Graphics") : parts.joined(separator: " · ")
    }

    private var thermalColor: Color {
        switch model.thermal.state {
        case .nominal: .green
        case .fair: .yellow
        case .serious: .orange
        default: .red
        }
    }

    // MARK: Cards

    private var cards: [OverviewCard] {
        let chrome = model.processes(in: .chrome)
        let vscode = model.processes(in: .vscode)
        let claude = model.processes(in: .claude)
        let other = model.processes(in: .other)
        var result: [OverviewCard] = []

        var chromeWorst = chrome.worst.map { "Worst: \($0.fullTitle) · \(Format.bytes($0.footprint))" }
        if model.chrome.connected, let tab = model.chrome.tabs
            .compactMap({ t in model.chrome.metrics[t.id].map { (t, $0) } })
            .max(by: { AppModel.tabScore($0.1) < AppModel.tabScore($1.1) })
        {
            chromeWorst = "Worst tab: \(tab.0.title.isEmpty ? Format.domain(tab.0.url) : tab.0.title)"
        }
        result.append(
            .init(
                section: .chrome, title: model.sidebarTitle(.chrome), symbol: Section.chrome.symbol,
                value: chrome.isEmpty ? "Not running" : Format.bytes(chrome.totalFootprint),
                detail: chrome.isEmpty ? nil : "\(chrome.count) processes · CPU \(Format.cpu(chrome.totalCPU))",
                worst: chromeWorst, active: !chrome.isEmpty))
        result.append(
            .init(
                section: .vscode, title: model.sidebarTitle(.vscode), symbol: Section.vscode.symbol,
                value: vscode.isEmpty ? "Not running" : Format.bytes(vscode.totalFootprint),
                detail: vscode.isEmpty ? nil : "\(vscode.count) processes · CPU \(Format.cpu(vscode.totalCPU))",
                worst: vscode.worst.map { "Worst: \($0.fullTitle) · \(Format.bytes($0.footprint))" },
                active: !vscode.isEmpty))
        let sessions = claude.filter { if case .claudeCodeSession = $0.role { true } else { false } }
        result.append(
            .init(
                section: .claude, title: "Claude", symbol: Section.claude.symbol,
                value: claude.isEmpty ? "Not running" : Format.bytes(claude.totalFootprint),
                detail: claude.isEmpty
                    ? nil : "\(sessions.count) session\(sessions.count == 1 ? "" : "s") · CPU \(Format.cpu(claude.totalCPU))",
                worst: claude.worst.map { "Worst: \($0.fullTitle) · \(Format.bytes($0.footprint))" },
                active: !claude.isEmpty))

        // Sleep
        let owners = model.notableBlockerPids
        let longest = model.caffeinates.min { $0.process.startTime < $1.process.startTime }
        result.append(
            .init(
                section: .sleep, title: "Sleep", symbol: Section.sleep.symbol,
                value: owners.isEmpty ? "Free to sleep" : "\(owners.count) keeping it awake",
                detail: nil,
                worst: longest.map { "Longest: \($0.args.plainDescription), \(Format.duration(Date().timeIntervalSince($0.process.startTime)))" }
                    ?? owners.first.map { "Held by \(model.displayName(ofPid: $0, fallback: "pid \($0)"))" },
                active: !owners.isEmpty))

        // Ports
        let portOwners = model.ports.compactMap { port in model.processIndex[port.pid].map { (port, $0) } }
        let topPort = portOwners.max { $0.1.footprint < $1.1.footprint }
        result.append(
            .init(
                section: .ports, title: "Ports", symbol: Section.ports.symbol,
                value: model.ports.isEmpty ? "None listening" : "\(model.ports.count) listening",
                detail: nil,
                worst: topPort.map { ":\($0.0.port) · \($0.1.displayName) · \(Format.bytes($0.1.footprint))" },
                active: !model.ports.isEmpty))

        // Runs
        let liveRuns = model.visibleRuns.filter { $0.endedAt == nil }
        let runProcs = liveRuns.flatMap { model.processes(forRun: $0) }
        result.append(
            .init(
                section: .runs, title: "Runs", symbol: Section.runs.symbol,
                value: liveRuns.isEmpty ? "Nothing running" : "\(liveRuns.count) running",
                detail: liveRuns.isEmpty ? nil : "\(Format.bytes(runProcs.totalFootprint)) · CPU \(Format.cpu(runProcs.totalCPU))",
                worst: liveRuns.max { model.runScore($0) < model.runScore($1) }
                    .map { "Worst: \(Format.middle($0.command.joined(separator: " "), limit: 40))" },
                active: !liveRuns.isEmpty))

        result.append(
            .init(
                section: .other, title: "Everything else", symbol: Section.other.symbol,
                value: Format.bytes(other.totalFootprint),
                detail: "\(other.count) processes · CPU \(Format.cpu(other.totalCPU))",
                worst: other.worst.map { "Worst: \($0.displayName) · \(Format.bytes($0.footprint))" }, active: true))
        return result
    }
}

struct OverviewCard {
    let section: Section
    let title: String
    let symbol: String
    let value: String
    let detail: String?
    let worst: String?
    let active: Bool
}

private struct OverviewCardView: View {
    let card: OverviewCard
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(card.title, systemImage: card.symbol).font(.headline)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
                Text(card.value)
                    .font(.system(.title2, design: .rounded, weight: .semibold))
                    .foregroundStyle(card.active ? Color.primary : Color.secondary)
                if let detail = card.detail {
                    Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if let worst = card.worst {
                    Divider()
                    Text(worst).font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 138, alignment: .topLeading)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(.separator))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }
}

private struct StatTile: View {
    let title: String
    let value: String
    let detail: String
    var tint: Color = .blue
    var fraction: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary).textCase(.uppercase)
            Text(value).font(.system(.title, design: .rounded, weight: .semibold))
                .foregroundStyle(fraction == nil ? tint : Color.primary)
            if let fraction {
                ProgressView(value: min(max(fraction, 0), 1)).tint(tint)
            }
            Spacer(minLength: 0)
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.separator))
    }
}

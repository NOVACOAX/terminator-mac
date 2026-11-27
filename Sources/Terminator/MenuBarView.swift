import AppKit
import SwiftUI
import TerminatorKit

struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let blockers = model.sleepBlockerCount
        HStack(spacing: 4) {
            MenuBarGlyph()
            Text(blockers > 0 ? "\(model.thermal.label) ☕ \(blockers)" : model.thermal.label)
        }
        .onChange(of: model.windowRequests) {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        // The label is the one view that exists from launch, so first-run setup opens from here.
        .task {
            if !model.settings.setupCompleted {
                openWindow(id: "setup")
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }
}

/// The template glyph from the bundle, or the flame symbol when run outside an app bundle.
private struct MenuBarGlyph: View {
    private static let image: NSImage? = {
        guard let image = NSImage(named: "MenuBarGlyph") else { return nil }
        image.isTemplate = true
        image.size = NSSize(width: 18, height: 18)
        return image
    }()

    var body: some View {
        if let image = Self.image {
            Image(nsImage: image)
        } else {
            Image(systemName: "flame")
        }
    }
}

struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let culprits = model.topCulprits(limit: 3)
        VStack(alignment: .leading, spacing: 12) {
            thermalLine

            VStack(alignment: .leading, spacing: 6) {
                Text("Using the most").font(.caption).foregroundStyle(.secondary)
                if culprits.isEmpty {
                    Text("Nothing is working hard right now.").foregroundStyle(.secondary)
                }
                ForEach(culprits, id: \.key) { culprit in
                    CulpritRow(culprit: culprit)
                }
            }

            let owners = model.notableBlockerPids
            if !owners.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Keeping your Mac awake").font(.caption).foregroundStyle(.secondary)
                    ForEach(owners, id: \.self) { pid in
                        BlockerRow(pid: pid)
                    }
                }
            }

            Divider()
            HStack {
                Button("Open Terminator") {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                .keyboardShortcut("o")
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
        .padding(14)
        .frame(width: 340)
        .onAppear {
            model.popoverVisible = true
            model.refresh()
        }
        .onDisappear { model.popoverVisible = false }
    }

    private var thermalLine: some View {
        HStack {
            Image(systemName: "thermometer.medium").foregroundStyle(thermalColor)
            Text("Heat: \(model.thermal.label)").font(.headline)
            if let t = model.thermal.cpuTemperatureC {
                Text(String(format: "%.0f °C", t)).foregroundStyle(.secondary)
                    .help(model.thermal.cpuAverageC.map { String(format: "Hottest CPU sensor. Average of all CPU sensors: %.0f °C", $0) } ?? "Hottest CPU sensor")
            }
            Spacer()
            Text("CPU \(Format.cpu(model.system.cpuPercent))").font(.callout).foregroundStyle(.secondary).monospacedDigit()
            if let gpu = model.gpu {
                Text(String(format: "GPU %.0f%%", gpu.utilization)).font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }

    private var thermalColor: Color {
        switch model.thermal.state {
        case .nominal: .green
        case .fair: .yellow
        case .serious: .orange
        default: .red
        }
    }
}

private struct CulpritRow: View {
    @Environment(AppModel.self) private var model
    let culprit: Culprit

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 0) {
                Text(culprit.title).lineLimit(1).truncationMode(.middle)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 8)
            switch culprit.action {
            case .kill(let target):
                if let p = model.processIndex[target.pid] {
                    KillButton(target: target, role: p.role, permission: model.permission(for: p), name: p.fullTitle)
                }
            case .closeTab(let id):
                Button("Close tab") { model.closeTab(id) }.controlSize(.small)
            case .endCaffeinate(let target):
                Button("End") { model.kill(target) }.controlSize(.small)
            }
        }
    }

    /// From the culprit itself, never from `processIndex`: that index is not observed, so a row reading it
    /// would keep showing the numbers from when it first appeared.
    private var detail: String? {
        if case .endCaffeinate = culprit.action { return nil }
        let parts = [culprit.memory.map(Format.bytes), culprit.cpu.map { "CPU \(Format.cpu($0))" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

private struct BlockerRow: View {
    @Environment(AppModel.self) private var model
    let pid: Int32

    var body: some View {
        let isCaffeinate = model.caffeinates.contains { $0.process.pid == pid }
        HStack {
            Image(systemName: "cup.and.saucer")
            Text(name).lineLimit(1)
            Spacer(minLength: 8)
            if let p = model.processIndex[pid] {
                KillButton(
                    target: p.target, role: p.role, permission: model.permission(for: p),
                    title: isCaffeinate ? "End" : "Quit", name: name)
            }
        }
    }

    private var name: String {
        if let c = model.caffeinates.first(where: { $0.process.pid == pid }) { return c.args.plainDescription }
        let fallback = model.assertions.first { $0.pid == pid }?.processName ?? "pid \(pid)"
        return model.displayName(ofPid: pid, fallback: fallback)
    }
}

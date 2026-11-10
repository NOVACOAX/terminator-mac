import SwiftUI
import TerminatorKit

struct ChromeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ChromeContent(chrome: model.chrome)
    }
}

private struct ChromeContent: View {
    @Environment(AppModel.self) private var model
    @ObservedObject var chrome: ChromeBridge

    var body: some View {
        let procs = model.processes(in: .chrome)
        let renderers = procs.filter { $0.role == .chromeRenderer }.sorted { $0.footprint > $1.footprint }
        let itself = procs.filter { $0.role != .chromeRenderer }.sorted { $0.footprint > $1.footprint }
        SectionScaffold(
            title: model.sidebarTitle(.chrome),
            subtitle: procs.isEmpty ? nil : "\(Format.bytes(procs.totalFootprint)) in \(procs.count) processes · CPU \(Format.cpu(procs.totalCPU))"
        ) {
            HStack(spacing: 10) {
                if chrome.measuring { ProgressView().controlSize(.small) }
                if let at = chrome.measuredAt {
                    Text("measured \(Text(at, style: .relative)) ago").font(.caption).foregroundStyle(.secondary)
                }
                Button("Measure tabs") { chrome.measure() }
                    .disabled(!chrome.connected || chrome.measuring)
            }
        } content: {
            if procs.isEmpty && chrome.tabs.isEmpty {
                EmptyState(symbol: "globe", title: "\(model.sidebarTitle(.chrome)) is not running")
            } else {
                List {
                    if !chrome.connected {
                        banner
                    }
                    if chrome.connected {
                        SwiftUI.Section {
                            ForEach(sortedTabs) { tab in
                                TabRow(tab: tab, metrics: chrome.metrics[tab.id])
                            }
                        } header: {
                            GroupHeader(title: "Tabs", subtitle: "\(chrome.tabs.count) open")
                        }
                    }
                    if !chrome.connected && !renderers.isEmpty {
                        SwiftUI.Section {
                            ForEach(renderers) { ProcessRow(process: $0, subtitle: "Runs the web pages in one or more tabs. Killing it shows “Aw, Snap” in those tabs") }
                        } header: {
                            GroupHeader(title: "Page renderers", subtitle: "\(renderers.count) processes", memory: renderers.totalFootprint, cpu: renderers.totalCPU)
                        }
                    }
                    SwiftUI.Section {
                        ForEach(itself) { ProcessRow(process: $0) }
                    } header: {
                        GroupHeader(
                            title: "\(model.sidebarTitle(.chrome)) itself", subtitle: "Browser, GPU and helper processes",
                            memory: itself.totalFootprint, cpu: itself.totalCPU)
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private var banner: some View {
        HStack(spacing: 10) {
            Image(systemName: "puzzlepiece.extension").foregroundStyle(.secondary)
            Text("Install the Terminator extension to see and close tabs").font(.callout)
            Spacer()
            Button("Settings") { model.selectedSection = .settings }.controlSize(.small)
        }
        .padding(8)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
    }

    /// Measured tabs first, biggest heap first; unmeasured keep the browser's order.
    private var sortedTabs: [ChromeTab] {
        let metrics = chrome.metrics
        guard !metrics.isEmpty else { return chrome.tabs }
        return chrome.tabs.enumerated().sorted { a, b in
            let ha = metrics[a.element.id]?.jsHeapBytes, hb = metrics[b.element.id]?.jsHeapBytes
            switch (ha, hb) {
            case (let x?, let y?): return x != y ? x > y : a.offset < b.offset
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.offset < b.offset
            }
        }.map(\.element)
    }
}

private struct TabRow: View {
    @Environment(AppModel.self) private var model
    let tab: ChromeTab
    let metrics: TabMetrics?

    var body: some View {
        var notes = [Format.domain(tab.url)]
        if tab.audible { notes.append("playing audio") }
        if tab.discarded { notes.append("asleep") }
        if let error = metrics?.error { notes.append(error) }
        return MetricRow(
            symbol: tab.audible ? "speaker.wave.2" : "macwindow",
            title: tab.title.isEmpty ? Format.domain(tab.url) : tab.title,
            subtitle: notes.joined(separator: " · "), memory: metrics?.jsHeapBytes, cpu: metrics?.cpuPercent
        ) {
            Button("Close tab") { model.closeTab(tab.id) }.controlSize(.small)
        }
    }
}

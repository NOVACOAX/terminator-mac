import SwiftUI
import TerminatorKit

struct VSCodeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let procs = model.processes(in: .vscode)
        let apps = Set(procs.map(\.appName)).sorted()
        SectionScaffold(
            title: model.sidebarTitle(.vscode),
            subtitle: procs.isEmpty ? nil : "\(Format.bytes(procs.totalFootprint)) in \(procs.count) processes · CPU \(Format.cpu(procs.totalCPU))"
        ) {
            if procs.isEmpty {
                EmptyState(symbol: "chevron.left.forwardslash.chevron.right", title: "No editor is running", message: "VS Code, Cursor and similar editors show up here.")
            } else {
                ColumnHeader()
                List {
                    ForEach(apps, id: \.self) { app in
                        VSCodeApp(app: app, procs: procs.filter { $0.appName == app }, multiple: apps.count > 1)
                    }
                }
                .listStyle(.inset)
            }
        }
    }
}

private struct VSCodeApp: View {
    @Environment(AppModel.self) private var model
    let app: String
    let procs: [ClassifiedProcess]
    let multiple: Bool

    private struct WindowGroup: Identifiable {
        let host: ClassifiedProcess
        var servers: [ClassifiedProcess]
        var terminals: [ClassifiedProcess] = []
        var title = ""
        var id: Int32 { host.id }
    }

    var body: some View {
        let (windows, looseTerminals) = groups()
        let itself = procs.filter {
            switch $0.role {
            case .vscodeMain, .vscodeWindow, .vscodeGPU, .vscodePtyHost, .vscodeService: true
            default: false
            }
        }
        let itselfOrdered = model.ordered(itself)

        ForEach(model.ordered(windows, by: { [$0.host] + $0.servers + $0.terminals.flatMap { [$0] + (model.members[$0.id] ?? []) } })) { w in
            let members = [w.host] + w.servers + w.terminals.flatMap { [$0] + (model.members[$0.id] ?? []) }
            SwiftUI.Section {
                ProcessRow(process: w.host, subtitle: "Runs the extensions for this window")
                ForEach(model.ordered(w.servers)) { s in
                    ProcessRow(process: s, title: s.displayName, indent: 1)
                }
                ForEach(w.terminals) { t in
                    ProcessTreeRows(roots: [t], depth: 1)
                }
            } header: {
                GroupHeader(
                    title: w.title, subtitle: multiple ? "Window in \(app)" : "Extensions, language servers and terminals",
                    memory: members.totalFootprint, cpu: members.totalCPU)
            }
        }
        if !looseTerminals.isEmpty {
            SwiftUI.Section {
                ProcessTreeRows(roots: looseTerminals)
            } header: {
                GroupHeader(title: "Terminals", subtitle: "Not matched to a window")
            }
        }
        SwiftUI.Section {
            ForEach(itselfOrdered) { ProcessRow(process: $0) }
        } header: {
            GroupHeader(title: "\(app) itself", subtitle: "Main, window, GPU and service processes", memory: itself.totalFootprint, cpu: itself.totalCPU)
        }
    }

    /// One group per extension host. Terminals belong to the window whose language servers work in
    /// the folder (or a parent of the folder) the terminal is in.
    private func groups() -> ([WindowGroup], [ClassifiedProcess]) {
        let hosts = procs.filter { $0.role == .vscodeExtensionHost }.sorted { $0.snapshot.startTime < $1.snapshot.startTime }
        var windows = hosts.map { host in
            WindowGroup(
                host: host,
                servers: procs.filter {
                    if case .vscodeLanguageServer = $0.role { return $0.parentGroupPid == host.id }
                    return false
                })
        }
        let terminals = procs.filter { if case .vscodeTerminal = $0.role { true } else { false } }
        var loose: [ClassifiedProcess] = []
        for t in terminals {
            guard !windows.isEmpty else { loose.append(t); continue }
            if windows.count == 1 { windows[0].terminals.append(t); continue }
            var best: (index: Int, length: Int)?
            if case .vscodeTerminal(let cwd?) = t.role {
                for (i, w) in windows.enumerated() {
                    for c in w.servers.compactMap({ $0.snapshot.cwd }) where c.count > 1 && (cwd == c || cwd.hasPrefix(c + "/")) {
                        if c.count > (best?.length ?? 0) { best = (i, c.count) }
                    }
                }
            }
            if let best { windows[best.index].terminals.append(t) } else { loose.append(t) }
        }
        let home = NSHomeDirectory()
        for i in windows.indices {
            var cwds = windows[i].servers.compactMap { $0.snapshot.cwd }
            for t in windows[i].terminals { if case .vscodeTerminal(let c?) = t.role { cwds.append(c) } }
            let names = cwds.filter { $0 != "/" && $0 != home }.map(Format.folderName)
            let counts = Dictionary(names.map { ($0, 1) }, uniquingKeysWith: +)
            windows[i].title = counts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? "Window \(i + 1)"
        }
        return (windows, loose)
    }
}

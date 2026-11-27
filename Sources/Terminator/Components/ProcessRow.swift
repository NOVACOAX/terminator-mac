import SwiftUI
import TerminatorKit

/// A classified process as a row with its Kill button.
struct ProcessRow: View {
    @Environment(AppModel.self) private var model
    let process: ClassifiedProcess
    var title: String?
    var subtitle: String?
    var indent = 0
    var killTitle = "Kill"
    /// Replaces the plain-words subtitle's trailing detail, e.g. the caffeinate state of a session.
    var extra: String?

    var body: some View {
        MetricRow(
            symbol: Describe.symbol(process), title: title ?? process.displayName,
            subtitle: [subtitle ?? Describe.subtitle(process), extra].compactMap { $0 }.joined(separator: " · "),
            memory: process.footprint, cpu: process.cpu, indent: indent
        ) {
            KillButton(
                target: process.target, role: process.role, permission: model.permission(for: process),
                title: killTitle, name: title ?? process.displayName)
        }
    }
}

/// Depth-first rows for `roots` and the processes nested under them (via `parentGroupPid`).
struct ProcessTreeRows: View {
    @Environment(AppModel.self) private var model
    let roots: [ClassifiedProcess]
    var depth = 0

    var body: some View {
        ForEach(roots) { root in
            ProcessRow(process: root, indent: depth)
            let kids = model.ordered(model.members[root.id] ?? [])
            if !kids.isEmpty {
                ProcessTreeRows(roots: kids, depth: depth + 1)
            }
        }
    }
}

/// Sum helpers.
extension Sequence where Element == ClassifiedProcess {
    var totalFootprint: UInt64 { reduce(0) { $0 + $1.footprint } }
    var totalCPU: Double { reduce(0) { $0 + $1.cpu } }
    var worst: ClassifiedProcess? { self.max { AppModel.score($0) < AppModel.score($1) } }
}

/// Ordering by the column chosen in `ColumnHeader` (largest first, the other column breaks ties).
extension AppModel {
    func comesFirst(memory a: UInt64, cpu ca: Double, before b: UInt64, cpu cb: Double) -> Bool {
        switch settings.sortBy {
        case .memory: a != b ? a > b : ca > cb
        case .cpu: ca != cb ? ca > cb : a > b
        }
    }

    func ordered<S: Sequence>(_ processes: S) -> [ClassifiedProcess] where S.Element == ClassifiedProcess {
        processes.sorted { comesFirst(memory: $0.footprint, cpu: $0.cpu, before: $1.footprint, cpu: $1.cpu) }
    }

    /// Groups (sessions, windows) by their totals.
    func ordered<T>(_ groups: [T], by members: (T) -> [ClassifiedProcess]) -> [T] {
        let totals = groups.map { g in let m = members(g); return (g, m.totalFootprint, m.totalCPU) }
        return totals.sorted { comesFirst(memory: $0.1, cpu: $0.2, before: $1.1, cpu: $1.2) }.map(\.0)
    }
}

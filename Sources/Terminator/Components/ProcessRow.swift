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
            let kids = (model.members[root.id] ?? []).sorted { $0.footprint > $1.footprint }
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

import Foundation
import TerminatorKit

extension AppModel {
    /// Live runs plus recently finished ones (<= 5 s). Hook and MCP-launch runs (`kind == .other`) that
    /// lasted under a second leave the list at once so they do not flicker; Bash-tool, user and
    /// unknown-kind runs always get the normal "Finished" state.
    var visibleRuns: [RunRecord] {
        let now = Date()
        return runs.filter { run in
            guard let ended = run.endedAt else { return true }
            if now.timeIntervalSince(ended) > 5 { return false }
            if run.kind == .other, ended.timeIntervalSince(run.startedAt) < 1 { return false }
            return true
        }
    }

    /// The command's own process and everything below it.
    func processes(forRun run: RunRecord) -> [ClassifiedProcess] {
        guard let root = run.childPid ?? Optional(run.termPid), processIndex[root] != nil else { return [] }
        var result: [ClassifiedProcess] = []
        var queue = [root]
        var seen: Set<Int32> = []
        while let pid = queue.popLast(), seen.insert(pid).inserted, result.count < 500 {
            if let p = processIndex[pid] { result.append(p) }
            queue.append(contentsOf: (processesByParent[pid] ?? []).map(\.id))
        }
        return result
    }

    func runScore(_ run: RunRecord) -> Double {
        processes(forRun: run).reduce(0) { $0 + AppModel.score($1) }
    }
}

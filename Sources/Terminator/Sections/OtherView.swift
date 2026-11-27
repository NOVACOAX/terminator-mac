import SwiftUI
import TerminatorKit

struct OtherView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let top = model.ordered(model.processes(in: .other)).prefix(15)
        let by = model.settings.sortBy == .cpu ? "CPU" : "memory"
        SectionScaffold(title: "Everything else", subtitle: "The 15 processes using the most \(by) that are not Chrome, an editor or Claude") {
            if top.isEmpty {
                EmptyState(symbol: "square.stack.3d.up", title: "Nothing to show yet")
            } else {
                ColumnHeader()
                List(Array(top)) { ProcessRow(process: $0) }
                    .listStyle(.inset)
            }
        }
    }
}

import SwiftUI
import TerminatorKit

struct OtherView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let top = model.processes(in: .other).sorted { AppModel.score($0) > AppModel.score($1) }.prefix(15)
        SectionScaffold(title: "Everything else", subtitle: "The 15 busiest processes that are not Chrome, an editor or Claude") {
            if top.isEmpty {
                EmptyState(symbol: "square.stack.3d.up", title: "Nothing to show yet")
            } else {
                List(Array(top)) { ProcessRow(process: $0) }
                    .listStyle(.inset)
            }
        }
    }
}

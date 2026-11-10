import SwiftUI

/// The common row layout: icon, name with a plain-words subtitle, memory, CPU, action.
struct MetricRow<Trailing: View>: View {
    let symbol: String
    var tint: Color = .secondary
    let title: String
    var subtitle: String?
    var memory: UInt64?
    var cpu: Double?
    var indent = 0
    var dimmed = false
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .frame(width: 20)
                .padding(.leading, CGFloat(indent) * 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(1).truncationMode(.middle)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            MetricCell(text: memory.map(Format.bytes), hot: (memory ?? 0) > 1_000_000_000).frame(width: 72)
            MetricCell(text: cpu.map(Format.cpu), hot: (cpu ?? 0) > 80).frame(width: 52)
            trailing.frame(minWidth: 96, alignment: .trailing)
        }
        .padding(.vertical, 3)
        .opacity(dimmed ? 0.55 : 1)
    }
}

struct MetricCell: View {
    let text: String?
    var hot = false

    var body: some View {
        Text(text ?? "")
            .monospacedDigit()
            .font(.callout)
            .foregroundStyle(hot ? Color.orange : Color.secondary)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// Section header for a group of rows, with column captions aligned to `MetricRow`.
struct GroupHeader<Trailing: View>: View {
    let title: String
    var subtitle: String?
    var memory: UInt64?
    var cpu: Double?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline).lineLimit(1).truncationMode(.middle)
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Text(memory.map(Format.bytes) ?? "").monospacedDigit().foregroundStyle(.secondary).frame(width: 72, alignment: .trailing)
            Text(cpu.map(Format.cpu) ?? "").monospacedDigit().foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
            trailing.frame(minWidth: 96, alignment: .trailing)
        }
        .textCase(nil)
        .padding(.vertical, 2)
    }
}

extension GroupHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil, memory: UInt64? = nil, cpu: Double? = nil) {
        self.init(title: title, subtitle: subtitle, memory: memory, cpu: cpu) { EmptyView() }
    }
}

struct EmptyState: View {
    let symbol: String
    let title: String
    var message: String?

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            if let message { Text(message) }
        }
    }
}

/// Standard container for a section: a title bar over content.
struct SectionScaffold<Content: View, Accessory: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.title2.weight(.semibold))
                    if let subtitle { Text(subtitle).font(.callout).foregroundStyle(.secondary) }
                }
                Spacer()
                accessory
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

extension SectionScaffold where Accessory == EmptyView {
    init(title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title: title, subtitle: subtitle, accessory: { EmptyView() }, content: content)
    }
}

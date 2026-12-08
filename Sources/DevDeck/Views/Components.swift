import DevDeckCore
import SwiftUI

extension Color {
    static func pressure(_ level: Int) -> Color {
        switch level {
        case 4...: return Theme.danger
        case 2...: return Theme.warning
        default: return Theme.success
        }
    }

    static func usage(_ fraction: Double) -> Color { Theme.level(fraction) }

    /// Kinds are told apart by their symbol, not by colour.
    static func kind(_ kind: GroupKind) -> Color { Theme.tint }

    static func severity(_ s: AlertSeverity) -> Color {
        switch s {
        case .critical: return Theme.danger
        case .warning: return Theme.warning
        case .info: return Theme.secondaryText
        }
    }
}

struct PageHeader<Trailing: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.largeTitle.weight(.semibold))
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            trailing()
        }
    }
}

extension PageHeader where Trailing == EmptyView {
    init(title: String, subtitle: String) {
        self.init(title: title, subtitle: subtitle) { EmptyView() }
    }
}

/// Cards in adaptive columns, like `LazyVGrid(.adaptive)`, but every card in a row gets that row's tallest height
/// (with `uniform`, every row the same), so a title that wraps or an extra line never leaves a card shorter than its
/// neighbours. Cards fill the height they are given with `.frame(maxHeight: .infinity, alignment: .top)`.
struct CardGrid: Layout {
    var minimum: CGFloat
    var spacing: CGFloat = 12
    var uniform = false

    private func columns(for width: CGFloat) -> Int {
        guard width.isFinite, width > 0 else { return 1 }
        return max(1, Int((width + spacing) / (minimum + spacing)))
    }

    private func metrics(_ width: CGFloat, _ subviews: Subviews) -> (columns: Int, item: CGFloat, rows: [CGFloat]) {
        let count = columns(for: width)
        let item = max(0, (width - spacing * CGFloat(count - 1)) / CGFloat(count))
        let heights = subviews.map { $0.sizeThatFits(ProposedViewSize(width: item, height: nil)).height }
        var rows: [CGFloat] = stride(from: 0, to: heights.count, by: count).map { start in
            heights[start..<min(start + count, heights.count)].max() ?? 0
        }
        if uniform, let tallest = rows.max() { rows = rows.map { _ in tallest } }
        return (count, item, rows)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // No width, or an unbounded one (an ideal-size pass): as wide as one row of every card at its minimum.
        let natural = minimum * CGFloat(max(subviews.count, 1)) + spacing * CGFloat(max(subviews.count - 1, 0))
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? natural
        let m = metrics(width, subviews)
        return CGSize(width: width, height: m.rows.reduce(0, +) + spacing * CGFloat(max(m.rows.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let m = metrics(bounds.width, subviews)
        var y = bounds.minY
        for (row, height) in m.rows.enumerated() {
            for column in 0..<m.columns {
                let index = row * m.columns + column
                guard index < subviews.count else { break }
                let x = bounds.minX + CGFloat(column) * (m.item + spacing)
                subviews[index].place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(width: m.item, height: height))
            }
            y += height + spacing
        }
    }
}

struct StatCard: View {
    let title: String
    let value: String
    let subtitle: String
    let symbol: String
    var tint: Color = .accentColor
    var fraction: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.secondaryText)
            Text(value)
                .font(.system(size: 20, weight: .semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if let fraction {
                ProgressView(value: min(max(fraction, 0), 1))
                    .tint(tint)
            }
            Spacer(minLength: 0)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(1)
        }
        .padding(16)
        // Stretches to its row's height (the subtitle stays at the bottom); alone it keeps its own size.
        .frame(maxWidth: .infinity, minHeight: 104, maxHeight: .infinity, alignment: .topLeading)
        .glass(cornerRadius: 12)
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(tint.opacity(fraction.map { $0 > 0.75 ? 0.7 : 0 } ?? 0), lineWidth: 1.5))
    }
}

struct KindIcon: View {
    let kind: GroupKind
    var size: CGFloat = 26

    var body: some View { IconTile(symbol: kind.symbol, size: size) }
}

struct Pill: View {
    let text: String
    var color: Color = .secondary

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 4))
    }
}

struct UsageBar: View {
    let fraction: Double
    var tint: Color = .accentColor

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.ink(0.10))
                Capsule().fill(tint).frame(width: max(3, geo.size.width * min(max(fraction, 0), 1)))
            }
        }
        .frame(height: 4)
    }
}

struct EmptyHint: View {
    let title: String
    let symbol: String
    let message: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.largeTitle).foregroundStyle(Theme.tertiaryText)
            Text(title).font(.system(.headline))
            if !message.isEmpty { Text(message).font(.callout).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center) }
        }
        .frame(maxWidth: .infinity)
        .padding(30)
    }
}

/// Floating status message at the bottom of the window.
struct ToastOverlay: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let toast = model.toast {
            Text(toast)
                .font(.callout.weight(.medium))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Capsule().fill(Theme.raised))
                .overlay(Capsule().strokeBorder(Theme.ink(0.16)))
                .shadow(radius: 8, y: 2)
                .padding(.bottom, 18)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .onTapGesture { model.toast = nil }
        }
    }
}

/// Kill button with a confirmation dialog.
struct KillButton: View {
    let title: String
    let message: String
    var label: String = L("Cerrar")
    var compact = false
    /// The icon in compact mode.
    var symbol = "xmark.circle.fill"
    let action: () async -> Void
    @State private var confirming = false
    @State private var running = false

    var body: some View {
        Button(role: .destructive) {
            confirming = true
        } label: {
            if running {
                ProgressView().controlSize(.small)
            } else if compact {
                Image(systemName: symbol)
            } else {
                Label(label, systemImage: "xmark.circle")
            }
        }
        // Hovering says what happens before anyone clicks: the action and its consequence.
        .help(label + ". " + message)
        .disabled(running)
        .confirmationDialog(title, isPresented: $confirming) {
            Button(label, role: .destructive) {
                running = true
                Task {
                    await action()
                    running = false
                }
            }
        } message: {
            Text(message)
        }
    }
}

func uptime(_ date: Date) -> String { Fmt.duration(since: date) }

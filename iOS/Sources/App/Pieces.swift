import SwiftUI

// Lays its views out like words, so details go on in the next line when the text is large.
struct Flow: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(subviews, width: proposal.width ?? .infinity)
        return CGSize(
            width: rows.map(\.width).max() ?? 0,
            height: rows.reduce(0) { $0 + $1.height } + CGFloat(max(rows.count - 1, 0)) * lineSpacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(subviews, width: bounds.width) {
            var x = bounds.minX
            for (index, size) in row.items {
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Line {
        var items: [(Int, CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(_ subviews: Subviews, width: CGFloat) -> [Line] {
        var rows = [Line()]
        for index in subviews.indices {
            var size = subviews[index].sizeThatFits(.unspecified)
            if size.width > width { size = subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil)) }
            let isFirst = rows[rows.count - 1].items.isEmpty
            // A width that was rounded to pixels still fits what it was measured for.
            if !isFirst, rows[rows.count - 1].width + spacing + size.width > width + 0.5 { rows.append(Line()) }
            let last = rows.count - 1
            rows[last].width += (rows[last].items.isEmpty ? 0 : spacing) + size.width
            rows[last].height = max(rows[last].height, size.height)
            rows[last].items.append((index, size))
        }
        return rows
    }
}

struct Count: View {
    let value: Int
    let symbol: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).imageScale(.small)
            Text(value.grouped).monospacedDigit()
        }
        .lineLimit(1).fixedSize()
    }
}

// A title in one font, with what stands between backticks set as code.
struct Title: View {
    let text: String

    var body: some View {
        let parts = text.split(separator: "`", omittingEmptySubsequences: false)
        // An odd backtick has no partner and is meant as it is.
        if parts.count > 2, !parts.count.isMultiple(of: 2) {
            parts.enumerated().reduce(Text(verbatim: "")) { text, part in
                let piece = Text(verbatim: String(part.element))
                return Text("\(text)\(part.offset.isMultiple(of: 2) ? piece : piece.fontDesign(.monospaced))")
            }
        } else {
            Text(verbatim: text)
        }
    }
}

struct Delta: View {
    let additions, deletions: Int

    var body: some View {
        HStack(spacing: 5) {
            if additions > 0 || deletions == 0 { Text("+\(additions.grouped)").foregroundStyle(Color.added) }
            if deletions > 0 { Text("−\(deletions.grouped)").foregroundStyle(Color.removed) }
        }
        .fontWeight(.medium).monospacedDigit().lineLimit(1).fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(additions) added, \(deletions) removed")
    }
}

// Shows a placeholder only when what it stands for takes a while. It goes away with the view that waited.
struct Patience<Content: View>: View {
    var delay = Duration.milliseconds(200)
    @ViewBuilder let content: Content
    @State private var isShown = false

    var body: some View {
        content.opacity(isShown ? 1 : 0)
            .accessibilityHidden(!isShown)
            .task {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                withAnimation(.easeIn(duration: 0.2)) { isShown = true }
            }
    }
}

struct Bone: View {
    var width: CGFloat?
    var height: CGFloat = 11

    var body: some View {
        RoundedRectangle(cornerRadius: height / 2.5, style: .continuous).fill(Color.primary.opacity(0.07))
            .frame(maxWidth: width ?? .infinity).frame(height: height)
    }
}

struct Notice: View {
    let text: String
    var symbol = "exclamationmark.triangle"
    var color = Color.warning
    var action: (title: String, run: () -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label {
                Text(text).foregroundStyle(Color.ink).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: symbol).foregroundStyle(color)
            }
            if let action {
                Button(action.title, action: action.run).fontWeight(.medium).foregroundStyle(Color.attention)
                    .buttonStyle(.plain).frame(minHeight: 32).contentShape(.rect)
            }
        }
        .font(.footnote)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct Message: View {
    let title: String
    var detail: String?
    var action: (title: String, run: () -> Void)?
    var other: (title: String, run: () -> Void)?

    var body: some View {
        VStack(spacing: 8) {
            Text(title).font(.headline).foregroundStyle(Color.ink)
            if let detail { Text(detail).font(.subheadline).foregroundStyle(Color.muted) }
            if let action {
                Button(action.title, action: action.run).buttonStyle(.bordered).padding(.top, 8)
            }
            if let other {
                Button(other.title, action: other.run).buttonStyle(.plain).font(.subheadline)
                    .foregroundStyle(Color.attention).frame(minHeight: 44).contentShape(.rect)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 32)
        .padding(.vertical, 48)
        .frame(maxWidth: .infinity)
    }
}

struct OfflineLabel: View {
    var body: some View {
        Label("Offline", systemImage: "wifi.slash").labelStyle(.titleAndIcon)
            .font(.footnote.weight(.medium)).foregroundStyle(Color.muted).lineLimit(1).fixedSize()
            .padding(.horizontal, 4)
    }
}

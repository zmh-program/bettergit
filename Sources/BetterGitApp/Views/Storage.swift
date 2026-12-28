import BetterGitCore
import SwiftUI

// What the worktrees of a project take on disk, split by what fills them.
struct StorageSummary: View {
    @Environment(Library.self) private var library
    let trees: [Worktree]
    var columns = 1

    var body: some View {
        let footprint = library.footprint
        let total = footprint.total(of: trees)
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(total.map { $0.total.size + ($0.partial ? "+" : "") } ?? "Not measured yet")
                    .font(.system(size: 13, weight: .semibold)).monospacedDigit().foregroundStyle(Color.ink)
                Text("in \(Subject.count(trees.count, "worktree"))")
                    .font(.system(size: 12.5)).monospacedDigit().foregroundStyle(Color.muted)
                Spacer(minLength: 0)
                Lingering(isActive: footprint.isMeasuring) {
                    ProgressView().controlSize(.mini).accessibilityLabel("Measuring")
                }
            }
            .frame(height: 16)
            .help(total?.partial == true ? "Some folders are still being measured or could not be read." : "")
            StorageBar(usage: total)
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 4) {
                let groups = StorageGroup.allCases
                ForEach(Array(stride(from: 0, to: groups.count, by: columns)), id: \.self) { first in
                    GridRow {
                        ForEach(first..<first + columns, id: \.self) { index in
                            if index < groups.count {
                                entry(groups[index], total)
                            } else {
                                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                            }
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Storage")
    }

    private func entry(_ group: StorageGroup, _ total: StorageUsage?) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2, style: .continuous).fill(Color(nsColor: group.color))
                .frame(width: 8, height: 8)
            Text(group.title).font(.system(size: 12)).foregroundStyle(Color.muted).lineLimit(1)
            Spacer(minLength: 4)
            Text(total.map { ($0.bytes[group] ?? 0).size } ?? "–")
                .font(.system(size: 12)).monospacedDigit().foregroundStyle(Color.ink).lineLimit(1).fixedSize()
        }
        .frame(maxWidth: .infinity, minHeight: 16)
        .help(group.examples)
        .accessibilityElement(children: .combine)
    }
}

// One bar for the whole, a part for every kind of content that is there.
struct StorageBar: View {
    let usage: StorageUsage?

    var body: some View {
        GeometryReader { proxy in
            let filled = StorageGroup.allCases.filter { (usage?.bytes[$0] ?? 0) > 0 }
            let room = proxy.size.width - CGFloat(max(filled.count - 1, 0))
            let total = Double(max(usage?.total ?? 0, 1))
            HStack(spacing: 1) {
                ForEach(filled, id: \.self) { group in
                    Rectangle().fill(Color(nsColor: group.color))
                        .frame(width: max(2, room * Double(usage?.bytes[group] ?? 0) / total))
                }
            }
            .frame(width: proxy.size.width, alignment: .leading)
        }
        .frame(height: 6)
        .background(Color.primary.opacity(0.07))
        .clipShape(.capsule)
        .accessibilityHidden(true)
    }
}

// The logo of a project, or its letters.
struct ProjectMark: View {
    @Environment(Library.self) private var library
    @Environment(\.colorScheme) private var scheme
    let repo: Repository
    var size: CGFloat = 20

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size / 4, style: .continuous)
        if let emblem = library.logo(of: repo).flatMap(Emblem.of) {
            let isBacked = emblem.tone == (scheme == .dark ? .dark : .light)
            Image(nsImage: emblem.image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                .padding(isBacked ? size / 8 : 0)
                .frame(width: size, height: size)
                .background(isBacked ? (scheme == .dark ? Color.white.opacity(0.92) : Color(white: 0.13)) : .clear)
                .clipShape(shape)
                .overlay { shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5) }
                .accessibilityHidden(true)
        } else {
            let letters = Library.letters(of: library.title(of: repo))
            Text(letters).font(.system(size: size * (letters.count > 1 ? 0.45 : 0.52), weight: .semibold))
                .foregroundStyle(Color.muted)
                .frame(width: size, height: size)
                .background(Color.primary.opacity(0.09), in: shape)
                .accessibilityHidden(true)
        }
    }
}

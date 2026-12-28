import BetterGitCore
import SwiftUI

struct InlineAnnotation {
    let segment: ReviewSegment
    let location: ReviewLocation
}

struct AnnotationKey: Hashable {
    let block: ObjectIdentifier
    let segment: ReviewSegment
    let folded: Bool
    let size: CGFloat
}

extension ReviewSegment {
    var reference: String {
        let lines = line == endLine ? "L\(line)" : "L\(line)–\(endLine)"
        return (side == .left ? "− " : "+ ") + lines
    }
}

struct InlineReview: View {
    let key: AnnotationKey
    let toggle: () -> Void
    let locate: () -> Void

    var body: some View {
        let mark = key.segment
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 9) {
                Image(systemName: "sparkles").font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color(nsColor: Theme.attention)).accessibilityHidden(true)
                Text("Agent").fontWeight(.semibold).foregroundStyle(Color.ink)
                Button(action: locate) {
                    Text(mark.reference).font(.system(size: 12.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(mark.side == .left ? Color.removed : Color.added)
                }
                .buttonStyle(.plain)
                .help("Highlight the annotated code")
                Spacer(minLength: 4)
                Button(action: toggle) {
                    Image(systemName: key.folded ? "chevron.down" : "chevron.up")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.muted)
                        .frame(width: 24, height: 18).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(key.folded ? "Expand Agent note" : "Collapse Agent note")
                .help(key.folded ? "Expand note" : "Collapse note")
            }
            .font(.system(size: 13))
            if !key.folded {
                Text(verbatim: mark.explanation)
                    .font(.system(size: max(14, key.size + 0.5))).lineSpacing(3)
                    .foregroundStyle(Color.ink).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, key.folded ? 6 : 11)
        .background(Color(nsColor: Theme.attention).opacity(0.055), in: .rect(cornerRadius: 9))
        .padding(.vertical, 7)
    }
}

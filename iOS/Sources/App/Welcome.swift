import SwiftUI

struct Welcome: View {
    let onDone: () -> Void
    @Environment(Pocket.self) private var pocket
    @Environment(\.dynamicTypeSize) private var size
    @State private var signsIn = false

    var body: some View {
        // Large text needs the whole page, so there the buttons follow what is said.
        let isLarge = size.isAccessibilitySize
        ScrollView {
            VStack(spacing: 40) {
                VStack(spacing: 20) {
                    Artwork()
                    Text("Welcome to Better Git").font(.largeTitle.bold()).multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                }
                VStack(alignment: .leading, spacing: 24) {
                    Benefit(
                        symbol: "tray.full", title: "Your pull requests first",
                        text: "Review requests and your own work arrive in one Inbox.")
                    Benefit(
                        symbol: "arrow.down.circle", title: "Read anywhere, even offline",
                        text: "Diffs and comments you open are saved on this iPhone.")
                    Benefit(
                        symbol: "eye", title: "Read-only by design",
                        text: "Better Git never comments, approves or merges.")
                }
                .frame(maxWidth: 440, alignment: .leading)
                if isLarge { buttons }
            }
            .padding(.horizontal, isLarge ? 20 : 32)
            .padding(.top, 56)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .hidesUnderBar()
        .safeAreaBar(edge: .bottom) {
            if !isLarge { buttons.padding(.horizontal, 24).padding(.vertical, 12) }
        }
        .background(Color(.systemBackground))
        .sheet(isPresented: $signsIn, onDismiss: finish) { SignInSheet() }
    }

    private func finish() { if pocket.account != nil { onDone() } }

    private var buttons: some View {
        VStack(spacing: 8) {
            Button {
                signsIn = true
            } label: {
                Text("Sign in with GitHub").frame(maxWidth: .infinity)
            }
            .prominent()
            Button(action: onDone) { Text("Continue Without an Account").frame(maxWidth: .infinity) }
                .buttonStyle(.borderless)
        }
        .multilineTextAlignment(.center)
        .controlSize(.large)
        .frame(maxWidth: 440)
    }
}

private struct Artwork: View {
    @ScaledMetric(relativeTo: .largeTitle) private var size = 88

    var body: some View {
        let size = min(size, 120)
        let shape = RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
        Image("Artwork").resizable().frame(width: size, height: size).clipShape(shape)
            // The artwork is black, and so can the page be.
            .overlay { shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5) }
            .accessibilityHidden(true)
    }
}

private struct Benefit: View {
    let symbol, title, text: String
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let layout =
            size.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        layout {
            Image(systemName: symbol).font(.title).foregroundStyle(.tint).frame(minWidth: 48)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

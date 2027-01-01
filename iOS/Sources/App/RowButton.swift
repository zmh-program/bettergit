import SwiftUI

// A row to press. What lights up is round and keeps away from the edges of the page, which the rows of the system do not
// do in a plain list.
struct RowButton<Label: View>: View {
    // Where the reader is, in a list of places on one page.
    var isSelected = false
    // It stays lit as long as what it leads to is open.
    var isOpen = false
    // Above and below what it shows.
    var room: CGFloat = 10
    // The rest of the row, which has a button of its own.
    var overhang: CGFloat = 0
    let action: () -> Void
    @ViewBuilder let label: Label
    // A short tap is over before anything could be seen of it.
    @State private var wasTapped = false

    var body: some View {
        Button {
            wasTapped = true
            Task {
                try? await Task.sleep(for: .milliseconds(90))
                wasTapped = false
            }
            action()
        } label: {
            label.multilineTextAlignment(.leading)
                .padding(EdgeInsets(top: room, leading: 16, bottom: room, trailing: overhang > 0 ? 0 : 16))
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
        }
        .buttonStyle(RowStyle(isLit: isOpen || wasTapped, isSelected: isSelected, overhang: overhang))
        // What a menu lifts is what lights up. The line below the row stays out of it, or it is gone until long after
        // the menu has closed.
        .contentShape(.contextMenuPreview, RowShape())
        .listRowInsets(EdgeInsets())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// Leads to a page. Back from it, the light goes out where one has been.
struct RowLink<Label: View>: View {
    let route: Route
    var room: CGFloat = 10
    var overhang: CGFloat = 0
    // The place to get ready whatever comes after it.
    var onOpen: () -> Void = {}
    @ViewBuilder let label: Label
    @Environment(Stage.self) private var stage
    // How many pages there were below the one that it opened.
    @State private var depth: Int?

    var body: some View {
        RowButton(isOpen: depth != nil, room: room, overhang: overhang) {
            onOpen()
            let count = stage.path.count
            stage.open(route)
            if stage.path.count > count { depth = count }
        } label: {
            label
        }
        .warms(route)
        // Only the row that was opened has to follow the path. Its page slides in first, so there is something to see.
        .onChange(of: depth.map { stage.path.count > $0 }) { _, isThere in
            guard isThere == false else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(240))
                if let depth, stage.path.count <= depth { self.depth = nil }
            }
        }
    }
}

private struct RowStyle: ButtonStyle {
    let isLit, isSelected: Bool
    let overhang: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background {
            ZStack {
                RowShape().fill(Color(.tertiarySystemFill)).opacity(isSelected ? 1 : 0)
                Light(shape: RowShape(), isOn: isLit || configuration.isPressed)
            }
            .padding(.trailing, -overhang)
        }
    }
}

// Something else to press that is as wide as the page, or a part of a card.
struct Lighting<Outline: Shape>: ButtonStyle {
    let shape: Outline

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background { Light(shape: shape, isOn: configuration.isPressed) }
    }
}

// It is there at once and takes its time to go out.
private struct Light<Outline: Shape>: View {
    let shape: Outline
    let isOn: Bool

    var body: some View {
        shape.fill(Color(.secondarySystemFill)).opacity(isOn ? 1 : 0)
            .animation(isOn ? nil : .easeOut(duration: 0.4), value: isOn)
    }
}

// What lights up of a row, as a part of the whole of it.
struct RowShape: Shape {
    func path(in rect: CGRect) -> Path {
        let light = rect.insetBy(dx: 8, dy: 1)
        return Path(roundedRect: light, cornerRadius: min(16, light.height / 2), style: .continuous)
    }
}

extension View {
    // The line below a row, from where its text begins.
    func line(from start: CGFloat) -> some View {
        alignmentGuide(.listRowSeparatorLeading) { _ in start }.alignmentGuide(.listRowSeparatorTrailing) {
            $0.width - 16
        }
    }
}

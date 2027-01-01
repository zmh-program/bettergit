import SwiftUI

// All files of a project in one list. Folders open where they are, so nothing is lost out of sight on the way down.
struct CodeSide<Heading: View>: View {
    let model: TreeModel
    let newest: String?
    @ViewBuilder let heading: Heading
    @Environment(Pocket.self) private var pocket
    @Environment(Stage.self) private var stage

    var body: some View {
        List {
            heading
            if let error = model.error, model.tree != nil {
                Notice(text: error, action: ("Try Again", { model.start(newest: newest) })).listRowSeparator(.hidden)
            }
            ForEach(model.rows) { row in
                Group {
                    if let file = row.file {
                        // Another repository that is linked here has no files of its own.
                        if file.size != nil {
                            RowLink(route: .file(place(file)), room: 0) { TreeRow(row: row) }
                                .contextMenu { FileActions(place: place(file)) }
                        } else {
                            TreeRow(row: row).foregroundStyle(.secondary).padding(.horizontal, 16)
                                .listRowInsets(EdgeInsets())
                        }
                    } else {
                        RowButton(room: 0) {
                            withAnimation(.snappy(duration: 0.28)) { model.toggle(row.path) }
                        } label: {
                            TreeRow(row: row)
                        }
                        .contextMenu { if !model.opened.isEmpty { closeAll } }
                    }
                }
                .listRowSeparator(.hidden)
            }
            if model.tree == nil {
                vacancy
            } else if model.rows.isEmpty {
                Vacancy(title: "No Files", symbol: "folder", detail: "Nothing was committed here yet.") {}
            } else if model.tree?.isCut == true {
                Text("This project is so large that GitHub lists only a part of its files.")
                    .font(.footnote).foregroundStyle(Color.muted).listRowSeparator(.hidden)
            }
        }
        .plainPage()
        .refreshable { await model.refresh() }
    }

    private var closeAll: some View {
        Button("Close All Folders", systemImage: "rectangle.compress.vertical") {
            withAnimation(.snappy(duration: 0.28)) { model.closeAll() }
        }
    }

    private func place(_ file: Tree.File) -> FileModel.Place {
        FileModel.Place(project: model.project, path: file.path, commit: model.tree?.sha, sha: file.sha)
    }

    @ViewBuilder private var vacancy: some View {
        if let error = model.error {
            if pocket.offline {
                Vacancy(
                    title: "You’re Offline", symbol: "wifi.slash", detail: "The files load when you’re connected again."
                ) { Button("Try Again") { model.start(newest: newest) } }
            } else {
                Vacancy(title: "Couldn’t Load the Files", symbol: "exclamationmark.triangle", detail: error) {
                    Button("Try Again") { model.start(newest: newest) }
                    if pocket.account == nil { Button("Sign In") { stage.sheet = .signIn } }
                }
            }
        } else {
            TreeBones()
        }
    }
}

private struct TreeRow: View {
    let row: TreeModel.Row
    @Environment(\.dynamicTypeSize) private var size
    @ScaledMetric(relativeTo: .body) private var step = 18

    var body: some View {
        HStack(spacing: 10) {
            Glyph(symbol: "chevron.right", size: 11, width: 10).fontWeight(.bold).foregroundStyle(.tertiary)
                .rotationEffect(.degrees(row.isOpen ? 90 : 0)).opacity(row.file == nil ? 1 : 0)
            Glyph(symbol: row.file.map { FileKind($0.path).symbol } ?? "folder.fill", width: 20)
                .foregroundStyle(row.file == nil ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
            Name(row.name).foregroundStyle(.primary).lines(1).truncationMode(.middle)
            Spacer(minLength: 8)
            // Large text has no room to spare.
            if row.file == nil, !size.isAccessibilitySize {
                Text(row.count.grouped).font(.footnote).monospacedDigit().foregroundStyle(Color.muted)
            }
        }
        .padding(.leading, CGFloat(min(row.depth, 8)) * min(step, 24))
        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.file == nil ? "\(row.name), \(row.count.counted("file"))" : row.name)
        .accessibilityValue(row.file == nil ? (row.isOpen ? "Expanded" : "Collapsed") : "")
        .accessibilityHint(row.depth > 0 ? "Level \(row.depth + 1)" : "")
    }
}

// What can be done with a file from any list.
struct FileActions: View {
    let place: FileModel.Place
    @Environment(Stage.self) private var stage

    var body: some View {
        Section {
            Button("History", systemImage: "clock.arrow.circlepath") {
                stage.open(.history(CommitsModel.Place(project: place.project, path: place.path)))
            }
            Button("Copy Path", systemImage: "doc.on.doc") { UIPasteboard.general.string = place.path }
        }
        WebActions(url: place.url)
    }
}

private struct TreeBones: View {
    var body: some View {
        Patience {
            VStack(alignment: .leading, spacing: 24) {
                ForEach(0..<12, id: \.self) { index in
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.07))
                            .frame(width: 18, height: 16)
                        Bone(width: [120, 90, 160, 110, 140, 80][index % 6])
                    }
                }
            }
            .padding(.leading, 22).padding(.vertical, 12)
        }
        .listRowSeparator(.hidden)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading files")
    }
}

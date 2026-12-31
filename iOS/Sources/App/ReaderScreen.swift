import SwiftUI

struct ReaderScreen: View {
    let id: PullID
    @Environment(Pocket.self) private var pocket
    @State private var model = ReaderModel()
    @State private var showsFiles = false
    @State private var title: String?

    var body: some View {
        @Bindable var model = model
        ReaderPage(id: id, pocket: pocket, model: model)
            .ignoresSafeArea()
            // The bar names the review once the title in the page has scrolled away.
            .navigationTitle(model.isPastTitle ? title?.replacing("`", with: "") ?? "" : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.surface, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                if pocket.offline { ToolbarItem(placement: .principal) { OfflineLabel() } }
                ToolbarItem(placement: .topBarTrailing) { menu }
                ToolbarItemGroup(placement: .bottomBar) {
                    if !model.entries.isEmpty { files }
                    Spacer()
                    if model.talks > 0 { talks }
                }
            }
            .sheet(isPresented: $showsFiles) {
                Outline(entries: model.entries, current: model.current) { path in
                    showsFiles = false
                    model.jump(to: path)
                }
            }
            .sheet(isPresented: $model.showsAccount) { Library() }
            .sheet(item: $model.whole) { WholeFile(whole: $0) }
            .onChange(of: pocket.review?.pull.title ?? pocket.preview?.title, initial: true) { _, new in
                if pocket.active == id, let new { title = new }
            }
    }

    private var files: some View {
        Button {
            showsFiles = true
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "list.bullet")
                Text("\((model.current ?? 0) + 1) / \(model.entries.count)").monospacedDigit()
                    .font(.subheadline.weight(.medium))
            }
            .padding(.horizontal, 4)
        }
        .accessibilityLabel("Files")
        .accessibilityValue("\((model.current ?? 0) + 1) of \(model.entries.count)")
    }

    private var talks: some View {
        HStack(spacing: 4) {
            Button("Previous Comment", systemImage: "chevron.up") { model.turn(-1) }
            Button("Next Comment", systemImage: "chevron.down") { model.turn(1) }
        }
        .labelStyle(.iconOnly)
    }

    private var menu: some View {
        Menu("More", systemImage: "ellipsis") {
            Section {
                Link(destination: id.url) { Label("Open on GitHub", systemImage: "arrow.up.right") }
                ShareLink(item: id.url)
            }
            Section {
                Button("Collapse Files", systemImage: "rectangle.compress.vertical") { model.fold(true) }
                Button("Expand Files", systemImage: "rectangle.expand.vertical") { model.fold(false) }
            }
            .disabled(model.entries.isEmpty)
            ControlGroup("Code Size") {
                Button("Smaller", systemImage: "textformat.size.smaller") { model.resize(-1) }
                Button("Larger", systemImage: "textformat.size.larger") { model.resize(1) }
            }
            .menuActionDismissBehavior(.disabled)
        }
    }
}

// Every file of the change. Reading goes on behind it at half height.
private struct Outline: View {
    let entries: [ReaderModel.Entry]
    let current: Int?
    let onSelect: (String) -> Void
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let shown = query.isEmpty ? entries : entries.filter { $0.path.localizedCaseInsensitiveContains(query) }
        let parts = Part.allCases.filter { part in shown.contains { $0.part == part } }
        let selected = current.flatMap { entries[safe: $0]?.id }
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    ForEach(parts, id: \.self) { part in
                        let files = shown.filter { $0.part == part }
                        Section {
                            ForEach(files) { row($0, isCurrent: $0.id == selected) }
                        } header: {
                            HStack {
                                Text(part.title)
                                Spacer()
                                Delta(
                                    additions: files.reduce(0) { $0 + $1.additions },
                                    deletions: files.reduce(0) { $0 + $1.deletions })
                            }
                            .font(.footnote.weight(.medium)).foregroundStyle(Color.muted).textCase(nil)
                            .padding(.horizontal, 16).padding(.vertical, 8)
                            .background(Color.surface)
                            .listRowInsets(EdgeInsets())
                        }
                    }
                }
                .listStyle(.plain)
                .environment(\.defaultMinListRowHeight, 44)
                .scrollContentBackground(.hidden)
                .background(Color.surface)
                .overlay {
                    if shown.isEmpty { ContentUnavailableView.search(text: query) }
                }
                .onAppear { if let selected { proxy.scrollTo(selected, anchor: .center) } }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Filter files")
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .navigationTitle(entries.count.counted("File"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func row(_ entry: ReaderModel.Entry, isCurrent: Bool) -> some View {
        Button {
            onSelect(entry.path)
        } label: {
            HStack(spacing: 11) {
                MarkView(entry.status).foregroundStyle(Color(uiColor: entry.status.color))
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.name).font(.subheadline.weight(.medium)).foregroundStyle(Color.ink)
                        .lineLimit(1).truncationMode(.middle)
                    if !entry.folder.isEmpty {
                        Text(entry.folder).font(.caption).foregroundStyle(Color.muted).lineLimit(1)
                            .truncationMode(.head)
                    }
                }
                Spacer(minLength: 6)
                if entry.talks > 0 {
                    Count(value: entry.talks, symbol: "bubble.fill")
                        .font(.caption.weight(.medium)).foregroundStyle(Color.attention)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(entry.talks.counted("thread"))
                }
                Delta(additions: entry.additions, deletions: entry.deletions).font(.caption)
            }
            .contentShape(.rect)
        }
        .listRowBackground(isCurrent ? Color.plate : Color.surface)
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        .listRowSeparator(.hidden)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(entry.name), \(entry.status.title)")
        .accessibilityAddTraits(isCurrent ? [.isSelected, .isButton] : .isButton)
    }
}

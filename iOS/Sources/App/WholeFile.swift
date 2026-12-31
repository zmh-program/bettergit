import SwiftUI
import UIKit

// A file from its first line to its last, with what the change added to it.
struct WholeFile: View {
    let whole: ReaderModel.Whole
    @Environment(Pocket.self) private var pocket
    @Environment(\.dismiss) private var dismiss
    @State private var inks: [Ink]?
    @State private var trouble: String?
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            Group {
                if let inks {
                    if inks.isEmpty {
                        Message(title: "This file is empty")
                    } else {
                        InkPage(inks: inks, line: whole.line).ignoresSafeArea()
                    }
                } else if let trouble {
                    Message(title: "Couldn’t load the file", detail: trouble, action: ("Try Again", { attempt += 1 }))
                } else {
                    CodeBones().frame(maxHeight: .infinity, alignment: .top)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.surface)
            .navigationTitle(whole.file.path.split(separator: "/").last.map(String.init) ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.surface, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
        }
        .task(id: attempt) { await load() }
    }

    private func load() async {
        trouble = nil
        do {
            let source = try await pocket.source(whole.file)
            let (added, path) = (whole.added, whole.file.path)
            let inks = await Task.detached {
                var inker = Inker(path: path, unit: Ink.unit(of: source.lines))
                return source.lines.enumerated().map { index, line in
                    inker.ink(
                        line, kind: added.contains(index + 1) ? .addition : .context, old: nil, new: index + 1)
                }
            }.value
            guard !Task.isCancelled else { return }
            self.inks = inks
        } catch {
            guard !Task.isCancelled else { return }
            trouble = error.localizedDescription
        }
    }
}

private struct InkPage: UIViewControllerRepresentable {
    let inks: [Ink]
    let line: Int?

    func makeUIViewController(context: Context) -> InkController { InkController(inks, line: line) }
    func updateUIViewController(_ controller: InkController, context: Context) {}
}

private final class InkController: CodeController {
    private let inks: [Ink]
    private var line: Int?
    private var breaks: [[Int]] = []

    init(_ inks: [Ink], line: Int?) {
        (self.inks, self.line) = (inks, line)
        super.init()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var digits: Int { String(inks.count).count }

    override func lay() {
        let first = breaks.isEmpty ? nil : tableView.indexPathsForVisibleRows?.first
        breaks = inks.map(setting.breaks)
        tableView.reloadData()
        tableView.layoutIfNeeded()
        if let first { tableView.scrollToRow(at: first, at: .top, animated: false) }
        guard let line, inks.indices.contains(line - 1) else { return }
        self.line = nil
        let path = IndexPath(row: line - 1, section: 0)
        tableView.scrollToRow(at: path, at: .middle, animated: false)
        tableView.layoutIfNeeded()
        (tableView.cellForRow(at: path) as? RailCell)?.flash()
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { breaks.count }

    override func tableView(_ tableView: UITableView, heightForRowAt path: IndexPath) -> CGFloat {
        setting.height(rows: breaks[path.row].count + 1)
    }

    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "ink", for: path)
        (cell as? InkCell)?.show(inks[path.row], setting, breaks[path.row])
        return cell
    }

    override func tableView(_ tableView: UITableView, shouldHighlightRowAt path: IndexPath) -> Bool {
        inks[path.row].cut != nil
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) { read(inks[path.row]) }

    override func tableView(
        _ tableView: UITableView, contextMenuConfigurationForRowAt path: IndexPath, point: CGPoint
    ) -> UIContextMenuConfiguration? {
        let inks = inks
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            UIMenu(
                children: self?.actions(for: inks[path.row]) {
                    Passage.around(path.row, in: inks.count) { inks[$0].source }
                } ?? [])
        })
    }
}

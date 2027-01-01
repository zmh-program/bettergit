import SwiftUI

// Everything that is checked for a commit, with what went wrong at the top.
struct ChecksSheet: View {
    @State private var model: ChecksModel
    private let page: URL?
    @Environment(Pocket.self) private var pocket

    init(_ project: Project, _ sha: String, in pocket: Pocket) {
        _model = State(initialValue: ChecksModel(project, sha, in: pocket))
        page = URL(string: "https://github.com/\(project.slug)/commit/\(sha)/checks")
    }

    var body: some View {
        NavigationStack {
            List {
                if let checks = model.checks {
                    if let error = model.error { Notice(text: error, action: ("Try Again", model.start)) }
                    ForEach(checks) { check in
                        row(check).listRowSeparator(check.id == checks.first?.id ? .hidden : .automatic, edges: .top)
                    }
                    if checks.isEmpty {
                        Message(
                            title: "No Checks", symbol: "checklist",
                            detail: model.note ?? "Nothing ran for this commit."
                        )
                        .listRowSeparator(.hidden)
                    } else if let note = model.note {
                        Text(note).font(.footnote).foregroundStyle(Color.muted).padding(.vertical, 8)
                            .listRowSeparator(.hidden)
                    }
                } else if model.isDenied {
                    Message(
                        title: "Only on GitHub", symbol: "checklist",
                        detail: "Your sign-in reads code and reviews of this project, but not its checks.",
                        action: page.map { page in ("Open on GitHub", { UIApplication.shared.open(page) }) }
                    )
                    .listRowSeparator(.hidden)
                } else if let error = model.error {
                    Message(
                        title: pocket.offline ? "You’re Offline" : "Couldn’t Load the Checks",
                        symbol: pocket.offline ? "wifi.slash" : "exclamationmark.triangle",
                        detail: pocket.offline ? "Checks load when you’re connected again." : error,
                        action: ("Try Again", model.start)
                    )
                    .listRowSeparator(.hidden)
                } else {
                    Waiting()
                }
            }
            .plainPage()
            .refreshable { await model.refresh() }
            .navigationTitle("Checks")
            .navigationSubtitle(summary)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { CloseButton() }
        }
        .overPage()
        .task { model.start() }
        .onDisappear { model.stop() }
    }

    private var summary: String {
        guard let checks = model.checks, !checks.isEmpty else { return "" }
        func count(_ result: Check.Result) -> Int { checks.count { $0.result == result } }
        return [(count(.failed), "failed"), (count(.running), "running"), (count(.passed), "passed")]
            .filter { $0.0 > 0 }.map { "\($0.0.grouped) \($0.1)" }.joined(separator: " · ")
    }

    private func row(_ check: Check) -> some View {
        RowButton {
            if let url = check.url { UIApplication.shared.open(url) }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: check.result.symbol).foregroundStyle(check.result.color)
                VStack(alignment: .leading, spacing: 2) {
                    Name(check.name).foregroundStyle(Color.primary)
                    if let note = check.note ?? check.group {
                        Text(note).font(.footnote).foregroundStyle(Color.muted).lineLimit(3)
                    }
                }
                Spacer(minLength: 8)
                if let seconds = check.seconds, seconds > 0 {
                    Text(
                        Duration.seconds(seconds),
                        format: .units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 2)
                    )
                    .font(.footnote).foregroundStyle(Color.muted).monospacedDigit()
                }
            }
        }
        .line(from: 46)
        .disabled(check.url == nil)
        .accessibilityElement(children: .combine)
        .accessibilityValue(check.result.title)
        .accessibilityHint(check.url == nil ? "" : "Opens the details in the browser")
    }
}

extension Check.Result {
    fileprivate var symbol: String {
        switch self {
        case .failed: "xmark.circle.fill"
        case .running: "clock.fill"
        case .passed: "checkmark.circle.fill"
        case .skipped: "minus.circle"
        }
    }

    fileprivate var color: Color {
        switch self {
        case .failed: .removed
        case .running: .warning
        case .passed: .added
        case .skipped: .secondary
        }
    }

    fileprivate var title: String {
        switch self {
        case .failed: "Failed"
        case .running: "Running"
        case .passed: "Passed"
        case .skipped: "Skipped"
        }
    }
}

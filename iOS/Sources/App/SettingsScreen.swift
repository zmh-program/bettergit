import SwiftUI
import UIKit

struct SettingsScreen: View {
    @Environment(Pocket.self) private var pocket
    @Environment(Stage.self) private var stage
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Appearance.key) private var appearance = Appearance.system
    @State private var bytes: Int?
    @State private var asksToSignOut = false
    @State private var asksToClear = false
    @State private var trouble: String?

    var body: some View {
        NavigationStack {
            Form {
                accountSection
                Section("Reading") {
                    CodeSizeRow()
                    Picker("Appearance", selection: $appearance) {
                        ForEach(Appearance.allCases, id: \.self) { Text($0.title) }
                    }
                }
                offlineSection
                Section("About") {
                    LabeledContent("Version", value: Self.version)
                }
            }
            .hidesUnderBar(.systemGroupedBackground)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { CloseButton() }
            .alert("That Didn’t Work", isPresented: isTroubled) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(trouble ?? "")
            }
        }
        .task { await measure() }
    }

    private static let version =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""

    private var isTroubled: Binding<Bool> { Binding(get: { trouble != nil }, set: { if !$0 { trouble = nil } }) }

    // MARK: Account

    @ViewBuilder private var accountSection: some View {
        Section {
            if let account = pocket.account {
                HStack(spacing: 12) {
                    Avatar(name: account.name, url: account.picture, size: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(account.fullName ?? account.name).font(.headline)
                        if account.fullName != nil { Text(account.name).font(.subheadline).foregroundStyle(.secondary) }
                    }
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
                LabeledContent("Access", value: account.app?.title ?? account.kind.title)
                if let page = pocket.choicePage {
                    Button {
                        stage.web.open(page, onClose: pocket.noteChoice)
                    } label: {
                        PageLabel(title: "Repository Access")
                    }
                }
                if let expires = account.expires {
                    LabeledContent("Expires") {
                        Text(expires, format: .dateTime.year().month().day())
                            .foregroundStyle(account.expiresSoon() || pocket.isRejected ? Color.removed : .secondary)
                    }
                }
                NavigationLink(account.renewal) { SignInPage(title: account.renewal) }
                Button("Sign Out", role: .destructive) { asksToSignOut = true }
                    .confirmationDialog("Sign Out?", isPresented: $asksToSignOut, titleVisibility: .visible) {
                        Button("Sign Out", role: .destructive, action: signOut)
                    } message: {
                        Text("Pull requests and files saved for \(account.name) are removed from this iPhone.")
                    }
            } else {
                NavigationLink {
                    SignInPage(title: "Sign In")
                } label: {
                    SignInLabel(text: "See review requests, your pull requests and private repositories.")
                }
            }
        } header: {
            Text("Account")
        } footer: {
            if pocket.isRejected { Text("GitHub no longer accepts this sign-in, so nothing new can load.") }
        }
    }

    private func signOut() {
        run {
            try await pocket.signOut()
            ReviewImages.shared.clear()
            dismiss()
        }
    }

    // MARK: Offline

    private var offlineSection: some View {
        @Bindable var pocket = pocket
        return Section {
            if pocket.account != nil { Toggle("Download Inbox for Offline", isOn: $pocket.downloadsInbox) }
            LabeledContent("Space Used", value: bytes?.formatted(.byteCount(style: .file)) ?? "")
            Button("Clear Saved Data", role: .destructive) { asksToClear = true }
                .disabled(bytes == 0)
                .confirmationDialog("Clear Saved Data?", isPresented: $asksToClear, titleVisibility: .visible) {
                    Button("Clear Saved Data", role: .destructive, action: clear)
                } message: {
                    Text(
                        "Saved pull requests, files and pictures are removed. Your projects and what you’ve read stay.")
                }
        } header: {
            Text("Offline")
        } footer: {
            if pocket.account != nil {
                Text("Up to ten unread pull requests are saved when your Inbox updates. Low Data Mode pauses this.")
            }
        }
    }

    private func clear() {
        run {
            try await pocket.clearSaved()
            ReviewImages.shared.clear()
            await measure()
        }
    }

    private func measure() async { bytes = await pocket.savedBytes() + ReviewImages.shared.bytes }

    private func run(_ work: @escaping () async throws -> Void) {
        Task { do { try await work() } catch { trouble = error.localizedDescription } }
    }
}

extension Account.Kind {
    fileprivate var title: String {
        switch self {
        case .fineGrained: "Fine-Grained Token"
        case .classic: "Classic Token"
        case .app: "GitHub App"
        }
    }
}

// The size of the code, with some of it to look at.
private struct CodeSizeRow: View {
    @State private var size = CodeSize.current

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Code Size")
                Spacer()
                if CodeSize.scale != 1 {
                    Button("Reset") {
                        CodeSize.scale = 1
                        size = CodeSize.current
                    }
                    .buttonStyle(.borderless)
                }
            }
            Slider(value: Binding(get: { size }, set: set), in: Setting.sizes) {
                Text("Code Size")
            } minimumValueLabel: {
                Image(systemName: "textformat.size.smaller").foregroundStyle(.secondary)
            } maximumValueLabel: {
                Image(systemName: "textformat.size.larger").foregroundStyle(.secondary)
            }
            // VoiceOver can't move a slider without steps, and would read the names of its two symbols.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Code Size")
            .accessibilityValue("\(size.formatted()) points")
            .accessibilityAdjustableAction { set($0 == .increment ? size + 1 : size - 1) }
            CodeSample(size: size).clipShape(.rect(cornerRadius: 10, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.hairline) }
                .accessibilityHidden(true)
        }
        .padding(.vertical, 6)
    }

    private func set(_ next: CGFloat) {
        size = CodeSize.fitted(next)
        CodeSize.set(size)
    }
}

private struct CodeSample: UIViewRepresentable {
    let size: CGFloat

    func makeUIView(context: Context) -> CodeSampleView { CodeSampleView() }
    func updateUIView(_ view: CodeSampleView, context: Context) { view.size = size }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: CodeSampleView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: uiView.height(width))
    }
}

private final class CodeSampleView: UIView {
    private let inks: [Ink]
    private let rows: [(plate: UIView, page: InkView)]
    var size: CGFloat = 12 { didSet { if size != oldValue { setNeedsLayout() } } }

    init() {
        var inker = Inker(path: "Greeting.swift", unit: 4)
        let lines: [(String, LineKind)] = [
            ("func greet(name: String) {", .context),
            ("    print(\"Hello, \" + name)", .deletion),
            ("    print(\"Hello, \\(name)!\")", .addition),
            ("}", .context),
        ]
        var inks = lines.enumerated().map { index, line in
            let number = index < 2 ? index + 11 : index + 10
            return inker.ink(line.0, kind: line.1, old: number, new: number)
        }
        Emphasis.apply(to: &inks, removed: 1..<2, added: 2..<3)
        self.inks = inks
        rows = inks.map { _ in (UIView(), InkView()) }
        super.init(frame: .zero)
        backgroundColor = Theme.surface
        for (row, ink) in zip(rows, inks) {
            row.plate.backgroundColor =
                ink.kind == .addition ? Theme.addedRow : ink.kind == .deletion ? Theme.removedRow : Theme.surface
            row.plate.addSubview(row.page)
            addSubview(row.plate)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private static let margin: CGFloat = 6

    func height(_ width: CGFloat) -> CGFloat {
        let setting = Setting(size: size, width: width, digits: 2)
        return inks.reduce(Self.margin * 2) { $0 + setting.height(rows: setting.breaks($1).count + 1) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0 else { return }
        let setting = Setting(size: size, width: bounds.width, digits: 2)
        var y = Self.margin
        for (row, ink) in zip(rows, inks) {
            let breaks = setting.breaks(ink)
            let height = setting.height(rows: breaks.count + 1)
            row.plate.frame = CGRect(x: 0, y: y, width: bounds.width, height: height)
            row.page.frame = row.plate.bounds
            row.page.show(ink, setting, breaks)
            y += height
        }
    }
}

import SwiftUI

// Takes a project or a link. A link on the pasteboard needs no typing.
struct OpenField: View {
    var onOpen: () -> Void = {}
    @Environment(Pocket.self) private var pocket
    @State private var text = ""
    @State private var trouble: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("owner/repo or a GitHub link", text: $text)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .submitLabel(.go)
                    .onSubmit { open(text) }
                    .onChange(of: text) { trouble = nil }
                if text.isEmpty {
                    PasteButton(payloadType: String.self) { items in
                        guard let link = items.first else { return }
                        Task { @MainActor in open(link) }
                    }
                    .labelStyle(.iconOnly).buttonBorderShape(.capsule).tint(Color.attention)
                } else {
                    Button("Open") { open(text) }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                        .tint(Color.attention)
                }
            }
            .frame(minHeight: 44)
            if let trouble { Text(trouble).font(.footnote).foregroundStyle(Color.removed) }
        }
    }

    private func open(_ input: String) {
        let input = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return }
        do {
            try pocket.open(input)
            (text, trouble) = ("", nil)
            onOpen()
        } catch {
            (text, trouble) = (input, error.localizedDescription)
        }
    }
}

struct Welcome: View {
    @Environment(Pocket.self) private var pocket
    @State private var showsAccount = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Better Git").font(.largeTitle.weight(.bold)).foregroundStyle(Color.ink)
                    Text("Read pull requests from start to finish. What you open stays on this iPhone.")
                        .font(.body).foregroundStyle(Color.muted)
                }
                OpenField().padding(.horizontal, 14).padding(.vertical, 4)
                    .background(Color.raised, in: .rect(cornerRadius: 14, style: .continuous))
                if let error = pocket.listError {
                    Notice(text: error, action: ("Try Again", { Task { await pocket.refreshList() } }))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Public repositories need no account.").foregroundStyle(Color.muted)
                    Button("Add a token for private ones") { showsAccount = true }.foregroundStyle(Color.attention)
                        .buttonStyle(.plain).frame(minHeight: 32).contentShape(.rect)
                }
                .font(.subheadline)
            }
            .padding(.horizontal, 20)
            .padding(.top, 64)
            .frame(maxWidth: 520, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showsAccount) { Library() }
    }
}

extension [Project] {
    // The last one that was opened comes first in the store. Here each one keeps its place, so none moves away from
    // under a finger.
    var inOrder: [Project] {
        sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
    }
}

struct Library: View {
    @Environment(Pocket.self) private var pocket
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section { OpenField { dismiss() } }
                if !pocket.projects.isEmpty {
                    Section("Projects") {
                        ForEach(pocket.projects.inOrder) { project in
                            Button {
                                pocket.select(project)
                                dismiss()
                            } label: {
                                HStack(spacing: 11) {
                                    Avatar(name: project.name, url: Faces.owner(of: project), size: 26, isRound: false)
                                    Text(project.slug).foregroundStyle(Color.ink).lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 0)
                                    if project == pocket.selected {
                                        Image(systemName: "checkmark").font(.footnote.weight(.semibold))
                                            .foregroundStyle(Color.attention)
                                    }
                                }
                                .contentShape(.rect)
                            }
                            .accessibilityAddTraits(project == pocket.selected ? .isSelected : [])
                        }
                        .onDelete { offsets in
                            let projects = pocket.projects.inOrder
                            for index in offsets { pocket.remove(projects[index]) }
                        }
                    }
                }
                Account()
            }
            .navigationTitle("Projects")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !pocket.projects.isEmpty { ToolbarItem(placement: .topBarLeading) { EditButton() } }
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
        }
    }
}

private struct Account: View {
    @Environment(Pocket.self) private var pocket
    @State private var token = ""
    @State private var trouble: String?
    @State private var isBusy = false

    private static let page = URL(string: "https://github.com/settings/personal-access-tokens/new")!

    var body: some View {
        Section {
            if let account = pocket.account {
                LabeledContent("Signed in", value: account)
                Button("Sign Out", role: .destructive) { run { try await pocket.signOut() } }.disabled(isBusy)
            } else {
                HStack {
                    SecureField("Read-only token", text: $token).textContentType(.password).submitLabel(.done)
                        .onSubmit(save)
                        .onChange(of: token) { trouble = nil }
                    if isBusy {
                        ProgressView()
                    } else if !token.isEmpty {
                        Button("Save", action: save).buttonStyle(.borderless).fontWeight(.medium)
                    }
                }
                Link("Create a token on GitHub", destination: Self.page)
            }
            if let trouble { Text(trouble).font(.footnote).foregroundStyle(Color.removed) }
        } header: {
            Text("GitHub")
        } footer: {
            if pocket.account == nil {
                Text(
                    "Only private repositories need one. Give it read access to Contents, Issues and Pull requests. It stays in the Keychain of this iPhone."
                )
            }
        }
    }

    private func save() {
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        run {
            try await pocket.saveToken(value)
            token = ""
        }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard !isBusy else { return }
        (isBusy, trouble) = (true, nil)
        Task {
            defer { isBusy = false }
            do { try await work() } catch { trouble = error.localizedDescription }
        }
    }
}

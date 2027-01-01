import SwiftUI

// Adds an app that the person registers with GitHub themselves. One sign-in then reads several accounts, and nobody
// else can get at them. It takes neither a server nor a secret.
struct OwnAppPage: View {
    @Environment(Pocket.self) private var pocket
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var trouble: String?
    // Something that is only worth knowing.
    @State private var hint: String?
    // GitHub knows it, but hands out no codes for it yet.
    @State private var unfinished: Registration?
    @State private var job: Task<Void, Never>?
    @State private var isBusy = false
    @State private var web = WebPage()
    @State private var clipboard = Clipboard()

    var body: some View {
        Form {
            if let app = pocket.ownApp { current(app) } else { steps }
        }
        .hidesUnderBar(.systemGroupedBackground)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaPadding(.bottom, 12)
        .navigationTitle("Your GitHub App")
        .navigationBarTitleDisplayMode(.inline)
        .watches(clipboard)
        // One that was registered before the person came back here.
        .task { if pocket.ownApp == nil, pocket.proposedApp != nil { look(isAnswered: false) } }
        .onDisappear {
            job?.cancel()
            web.close()
        }
    }

    private func current(_ app: Registration) -> some View {
        Section {
            LabeledContent("Name", value: app.title)
            Button {
                web.open(app.settings) {}
            } label: {
                PageLabel(title: "Settings on GitHub")
            }
            Button("Stop Using This App", role: .destructive) { withAnimation { pocket.removeApp() } }
        } footer: {
            Text(
                "New sign-ins go through this app. If you stop using it here, you stay signed in, and it stays on GitHub."
            )
        }
    }

    @ViewBuilder private var steps: some View {
        Section {
            Step(
                number: 1, title: "Register an App on GitHub",
                text:
                    "The name and the read-only permissions are filled in. Turn on “Enable Device Flow”, then create the app at the end of the page."
            )
            Button {
                web.open(pocket.appForm()) { look() }
            } label: {
                PageLabel(title: "Register on GitHub")
            }
            .inStep()
        }
        Section {
            Step(
                number: 2, title: "Come Back Here",
                text:
                    "When you close GitHub, the new app is found by its name. You can also paste its link or Client ID."
            )
            VStack(alignment: .leading, spacing: 10) {
                if isBusy { Checking() } else { field }
                if let trouble { Trouble(text: trouble) }
                if let hint { Text(hint).font(.footnote).foregroundStyle(.secondary).padding(.bottom, 4) }
            }
            .inStep()
            if let unfinished, !isBusy {
                Button {
                    web.open(unfinished.settings) { add { unfinished } }
                } label: {
                    PageLabel(title: "Open the App’s Settings")
                }
                .inStep()
            }
        } footer: {
            Text(
                "Whoever manages a GitHub App can read the repositories it’s installed on, so only add your own. Better Git never asks for a secret or a private key."
            )
        }
    }

    private var field: some View {
        HStack(spacing: 8) {
            TextField("Link or Client ID", text: $text)
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.asciiCapable)
                .submitLabel(.done)
                .onSubmit { add(text) }
                .onChange(of: text) { if !text.isEmpty { (trouble, hint, unfinished) = (nil, nil, nil) } }
            if text.isEmpty {
                if clipboard.hasText {
                    PasteButton(supportedContentTypes: [.url, .plainText]) { providers in
                        providers.first?.loadAddress { add($0 ?? "") }
                    }
                    .buttonBorderShape(.capsule).tint(Color.filled)
                }
            } else {
                Button("Add") { add(text) }.prominent()
            }
        }
    }

    private func add(_ text: String) { add { try await pocket.findApp(Registration.Mention(text)) } }

    // GitHub takes a moment until it shows a new app to everyone.
    private func look(isAnswered: Bool = true) {
        clipboard.look()
        guard let name = pocket.proposedApp, let slug = Registration.Mention.slug(of: name) else { return }
        add {
            for pause in isAnswered ? [0, 1, 2] : [0] {
                try await Task.sleep(for: .seconds(pause))
                if let app = try? await pocket.findApp(.slug(slug)) { return app }
            }
            try Task.checkCancellation()
            if isAnswered { hint = "“\(name)” isn’t there yet. If you chose another name, paste the link of its page." }
            return nil
        }
    }

    private func add(_ find: @escaping () async throws -> Registration?) {
        guard !isBusy else { return }
        (isBusy, trouble, hint, unfinished) = (true, nil, nil, nil)
        job = Task {
            defer { isBusy = false }
            var found: Registration?
            do {
                found = try await find()
                guard let found else { return }
                try await pocket.addApp(found)
                dismiss()
            } catch is CancellationError {
            } catch {
                trouble = explained(error)
                if error as? DeviceFlow.Failure == .disabled { unfinished = found }
            }
        }
    }
}

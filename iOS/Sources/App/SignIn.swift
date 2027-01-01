import AuthenticationServices
import SwiftUI
import UniformTypeIdentifiers

struct SignInSheet: View {
    @Environment(Pocket.self) private var pocket

    var body: some View {
        NavigationStack {
            SignInPage(title: pocket.account?.renewal ?? "Sign In").toolbar { CloseButton() }
        }
    }
}

extension Account {
    // What there is to do when GitHub no longer accepts this one.
    var renewal: String { kind == .app ? "Sign In Again" : "Update Token" }
}

struct CloseButton: ToolbarContent {
    @Environment(\.dismiss) private var dismiss

    var body: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } }
    }
}

// Offers an account wherever there is none.
struct SignInLabel: View {
    let text: String
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        HStack(spacing: 12) {
            if !size.isAccessibilitySize {
                Image(systemName: "person.crop.circle.badge.plus").font(.title2).foregroundStyle(.tint)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Sign in with GitHub").foregroundStyle(.tint)
                Text(text).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// GitHub's form for a token, filled in. Repository access is the one thing that an address can't choose.
private let tokenPage = URL(string: "https://github.com/settings/personal-access-tokens/new")!.appending(
    queryItems: [
        URLQueryItem(name: "name", value: "Better Git for iPhone"),
        URLQueryItem(name: "description", value: "Reads code and reviews on this iPhone. It can’t write."),
        URLQueryItem(name: "expires_in", value: "90"),
    ] + Registration.permissions)

// What there is to tell about a sign-in that failed.
func explained(_ error: any Error) -> String {
    error as? ReaderError == .offline
        ? "You’re offline. Connect to the internet and try again." : error.localizedDescription
}

struct SignInPage: View {
    let title: String
    @Environment(Pocket.self) private var pocket
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var trouble: String?
    @State private var job: Task<Void, Never>?
    @State private var isBusy = false
    @State private var guest: Account?
    @State private var question = Question()
    @State private var web = WebPage()
    @State private var clipboard = Clipboard()
    @State private var code: DeviceFlow.Code?
    @State private var refusal: String?
    // Counts the codes that were asked for.
    @State private var attempt = 0
    @State private var usesToken = false
    // Nobody told the app of this sign-in yet what it may read.
    @State private var choice: URL?

    var body: some View {
        Group {
            if let guest {
                Greeting(account: guest, onChoose: choice.map { page in { choose(on: page) } }) { dismiss() }
            } else {
                steps
            }
        }
        .task(id: "\(pocket.app?.client ?? "") \(attempt)") { await connect() }
        .navigationTitle(guest == nil ? title : "")
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.success, trigger: guest) { $1 != nil }
        .watches(clipboard)
        .onDisappear {
            job?.cancel()
            web.close()
            text = ""
        }
    }

    private var steps: some View {
        Form {
            if let app = pocket.app {
                Section {
                    CodeCard(code: code, refusal: refusal, onOpen: enter) { attempt += 1 }
                } footer: {
                    Text(
                        pocket.ownApp == nil
                            ? "You sign in through the GitHub App “\(app.title)”. It can only read. Whoever manages it can also read the repositories it’s installed on."
                            : "You sign in through your GitHub App “\(app.title)”.")
                }
            }
            if pocket.app == nil || usesToken { tokenSteps }
            Section {
                if pocket.app != nil, !usesToken {
                    Button("Use a Token Instead") { withAnimation { usesToken = true } }
                }
                NavigationLink(pocket.ownApp == nil ? "Use Your Own GitHub App" : "Your GitHub App") { OwnAppPage() }
            } footer: {
                if pocket.app == nil || usesToken {
                    Text("A token reads one account or organization. An app of your own reads all you install it on.")
                }
            }
        }
        .hidesUnderBar(.systemGroupedBackground)
        .scrollDismissesKeyboard(.interactively)
        // The keyboard stays clear of the field alone, and the button beside that is higher.
        .safeAreaPadding(.bottom, 12)
        .confirmationDialog(
            "Switch to \(question.name)?", isPresented: question.isAsked, titleVisibility: .visible
        ) {
            Button("Switch Account", role: .destructive) { question.answer(true) }
            Button("Cancel", role: .cancel) { question.answer(false) }
        } message: {
            Text("This is another account. What is saved here for \(pocket.account?.name ?? "") is removed.")
        }
    }

    // MARK: With a code

    private func connect() async {
        (code, refusal) = (nil, nil)
        guard let app = pocket.app else { return }
        let flow = pocket.flow(app)
        do {
            let next = try await flow.code()
            code = next
            let grant = try await flow.grant(for: next)
            web.close()
            try await pocket.signIn(grant, through: app) { await question.ask($0) }
            try await greet()
        } catch is CancellationError {
            if !Task.isCancelled { refusal = "You’re still signed in as \(pocket.account?.name ?? "")." }
        } catch {
            web.close()
            let isBroken = [.disabled, .unknown].contains(error as? DeviceFlow.Failure)
            // Only its owner can do something about that.
            refusal = explained(isBroken && pocket.ownApp == nil ? DeviceFlow.Failure.unavailable : error)
        }
    }

    // The code stays on this phone and leaves the clipboard when it no longer counts.
    private func enter(_ code: DeviceFlow.Code) {
        UIPasteboard.general.setItems(
            [[UTType.utf8PlainText.identifier: code.user]],
            options: [.localOnly: true, .expirationDate: code.expires])
        web.open(code.page) {}
    }

    private func greet() async throws {
        withAnimation { guest = pocket.account }
        // The answer comes while there is something else to look at. Nobody waits for a slow one.
        let asks = Task { await pocket.needsChoice() }
        let limit = Task {
            try await Task.sleep(for: .seconds(4))
            asks.cancel()
        }
        defer { limit.cancel() }
        try await Task.sleep(for: .seconds(1.3))
        if await asks.value, let page = pocket.choicePage {
            withAnimation { choice = page }
        } else {
            dismiss()
        }
    }

    private func choose(on page: URL) {
        web.open(page) {
            pocket.noteChoice()
            dismiss()
        }
    }

    // MARK: With a token

    @ViewBuilder private var tokenSteps: some View {
        Section {
            Step(
                number: 1, title: "Create a Read-Only Token",
                text:
                    "GitHub opens with the permissions filled in. Choose “All repositories”, generate the token and copy it."
            )
            Button {
                web.open(tokenPage) { clipboard.look() }
            } label: {
                PageLabel(title: "Create Token on GitHub")
            }
            .inStep()
        }
        Section {
            Step(
                number: 2, title: "Paste the Token",
                text:
                    "It’s kept in the Keychain of this iPhone and only sent to GitHub. The Paste button also clears it from the clipboard."
            )
            VStack(alignment: .leading, spacing: 10) {
                if isBusy { Checking() } else { field }
                if let trouble { Trouble(text: trouble) }
            }
            .inStep()
        }
    }

    private var field: some View {
        HStack(spacing: 8) {
            // Nobody reads it over a shoulder or in a picture of the screen, and no keyboard learns it.
            SecureField("github_pat_…", text: $text)
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.asciiCapable)
                .submitLabel(.go).privacySensitive().accessibilityLabel("Token")
                .onSubmit { signIn(text) }
                .onChange(of: text) { if !text.isEmpty { trouble = nil } }
            if text.isEmpty {
                // With nothing to paste it would only stand there and look broken.
                if clipboard.hasText {
                    PasteButton(payloadType: String.self) { items in
                        Task { @MainActor in signIn(items.first ?? "", pasted: UIPasteboard.general.changeCount) }
                    }
                    .buttonBorderShape(.capsule).tint(Color.filled)
                }
            } else {
                Button("Sign In") { signIn(text) }.prominent()
            }
        }
    }

    // What was pasted leaves the clipboard once it is in the Keychain, unless something else was copied since then.
    private func signIn(_ token: String, pasted: Int? = nil) {
        guard !isBusy else { return }
        (isBusy, trouble) = (true, nil)
        job = Task {
            defer { isBusy = false }
            do {
                try await pocket.signIn(token: token) { await question.ask($0) }
                text = ""
                if let pasted, UIPasteboard.general.changeCount == pasted { UIPasteboard.general.items = [] }
                try await greet()
            } catch is CancellationError {
            } catch ReaderError.rejected {
                trouble = "GitHub doesn’t accept this token. Copy it again, or create a new one."
            } catch {
                trouble = explained(error)
            }
        }
    }
}

// The code that GitHub asks for, for as long as it counts.
private struct CodeCard: View {
    let code: DeviceFlow.Code?
    let refusal: String?
    let onOpen: (DeviceFlow.Code) -> Void
    let onRetry: () -> Void
    @State private var isOpened = false

    var body: some View {
        VStack(spacing: 20) {
            if let refusal {
                Text(refusal).foregroundStyle(.secondary)
                Button("Get a New Code", action: onRetry).buttonStyle(.bordered).buttonBorderShape(.capsule)
            } else {
                Text("Enter this code on GitHub to connect this iPhone.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Group {
                    if let code {
                        Text(code.user).textSelection(.enabled).speechSpellsOutCharacters()
                    } else {
                        Patience { Text("0000-0000").redacted(reason: .placeholder) }
                    }
                }
                .font(.system(.largeTitle, design: .monospaced, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.4)
                Button {
                    guard let code else { return }
                    isOpened = true
                    onOpen(code)
                } label: {
                    Text("Copy Code and Open GitHub").frame(maxWidth: .infinity)
                }
                .prominent().controlSize(.large).disabled(code == nil)
                if isOpened, code != nil {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Waiting for GitHub…").font(.footnote).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .onChange(of: code) { if code == nil { isOpened = false } }
    }
}

struct Checking: View {
    var body: some View {
        HStack(spacing: 12) {
            ProgressView()
            Text("Checking with GitHub…").foregroundStyle(.secondary)
        }
        .frame(minHeight: 34)
        .accessibilityElement(children: .combine)
    }
}

struct Trouble: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.footnote).foregroundStyle(Color.removed).padding(.bottom, 4)
    }
}

// One part of what the person does on GitHub and here.
struct Step: View {
    let number: Int
    let title, text: String
    @Environment(\.dynamicTypeSize) private var size
    @ScaledMetric(relativeTo: .title3) private var width = StepColumn.width

    var body: some View {
        let layout =
            size.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: StepColumn.spacing))
        layout {
            Image(systemName: "\(number).circle.fill").font(.title3).foregroundStyle(.tint).frame(width: width)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

// Puts what belongs to a step under its text and not under its number.
private struct StepColumn: ViewModifier {
    static let width: CGFloat = 24
    static let spacing: CGFloat = 12
    @Environment(\.dynamicTypeSize) private var size
    @ScaledMetric(relativeTo: .title3) private var width = Self.width

    func body(content: Content) -> some View {
        // The line above and below would start at the first text otherwise, which can be that of a button.
        content.alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            .padding(.leading, size.isAccessibilitySize ? 0 : width + Self.spacing)
    }
}

extension View {
    func inStep() -> some View { modifier(StepColumn()) }
}

// Shows for a moment whom GitHub knows this as. It stays as long as there is something left to choose.
private struct Greeting: View {
    let account: Account
    var onChoose: (() -> Void)?
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 32) {
            VStack(spacing: 16) {
                Avatar(name: account.name, url: account.picture, size: 88)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "checkmark.circle.fill").font(.title).foregroundStyle(.white, Color.added)
                    }
                VStack(spacing: 4) {
                    Text(account.fullName ?? account.name).font(.title2.bold())
                    Text("Signed in as \(account.name)").foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            if let onChoose {
                VStack(spacing: 12) {
                    Text("Choose the repositories that Better Git may read. Until then, it only sees public ones.")
                        .font(.subheadline).foregroundStyle(.secondary).padding(.bottom, 8)
                    Button(action: onChoose) { Text("Choose on GitHub").frame(maxWidth: .infinity) }.prominent()
                    Button(action: onClose) { Text("Not Now").frame(maxWidth: .infinity) }.buttonStyle(.borderless)
                }
                .controlSize(.large)
                .frame(maxWidth: 360)
                .transition(.opacity)
            }
        }
        .multilineTextAlignment(.center)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }
}

// Holds a sign-in back until the person has said whether it is wanted.
@MainActor @Observable
private final class Question {
    private(set) var name = ""
    private var reply: CheckedContinuation<Bool, Never>?

    var isAsked: Binding<Bool> { Binding(get: { self.reply != nil }, set: { if !$0 { self.answer(false) } }) }

    func ask(_ profile: Profile) async -> Bool {
        answer(false)
        name = profile.login
        return await withCheckedContinuation { reply = $0 }
    }

    func answer(_ isWanted: Bool) {
        let pending = reply
        reply = nil
        pending?.resume(returning: isWanted)
    }
}

// Leads to a page of GitHub.
struct PageLabel: View {
    let title: String

    var body: some View {
        HStack {
            Text(title)
            Spacer(minLength: 8)
            Image(systemName: "arrow.up.right").imageScale(.small).accessibilityHidden(true)
        }
    }
}

// Says why a repository can be missing, where the app is not allowed to read all of them.
struct ChoiceRow: View {
    let page: URL
    @Environment(Pocket.self) private var pocket
    @Environment(Stage.self) private var stage

    var body: some View {
        Button {
            stage.web.open(page, onClose: pocket.noteChoice)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                PageLabel(title: "Choose Repositories on GitHub").foregroundStyle(.tint)
                // Without a level of its own, as a button in a form would make it a pale blue.
                Text("Better Git reads private repositories only where you allow it.")
                    .font(.footnote).foregroundStyle(Color(.secondaryLabel))
            }
            .accessibilityElement(children: .combine)
        }
    }
}

// Shows a page of GitHub inside the app, where the app of GitHub can't take the link away. It knows who is signed in
// in Safari.
@MainActor
final class WebPage: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    func open(_ url: URL, onClose: @escaping @MainActor () -> Void) {
        close()
        let session = ASWebAuthenticationSession(url: url, callback: .customScheme("bettergit")) { @Sendable _, _ in
            Task { @MainActor in onClose() }
        }
        session.presentationContextProvider = self
        session.start()
        self.session = session
    }

    func close() {
        session?.cancel()
        session = nil
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes[0]
        return scene.keyWindow ?? ASPresentationAnchor(windowScene: scene)
    }
}

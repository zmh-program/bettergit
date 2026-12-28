import BetterGitCore
import SwiftUI

extension ReviewAgent {
    // What can be chosen, by the value that is saved for it. Nothing saved leaves it to the agent. For DeepSeek that
    // comes to no reasoning, which therefore is not offered twice.
    var effortChoices: [(value: String, title: String)] {
        guard self == .deepSeek else { return [("", "CLI default")] + efforts.map { ($0, Self.title(ofEffort: $0)) } }
        return [("", "Off")] + efforts.filter { $0 != "off" }.map { ($0, Self.title(ofEffort: $0)) }
    }

    private static func title(ofEffort effort: String) -> String {
        effort == "xhigh" ? "Extra High" : effort.capitalized
    }

    // The models that are known by name. Any other agent takes the names its CLI knows.
    var modelChoices: [(value: String, title: String)] {
        self == .deepSeek ? [("", "DeepSeek Flash"), ("deepseek-v4-pro", "DeepSeek V4 Pro")] : []
    }

    // Who gets to read what Agent reads, and who pays for it.
    var terms: String {
        "Agent sends the code and text it reads to \(self == .deepSeek ? title : "the provider of your \(title) CLI"). "
            + "This may use your account’s quota."
    }
}

extension Preferences {
    var agent: ReviewAgent {
        get { profile.agent }
        set { selectAgent(newValue) }
    }

    var effort: String {
        get { profile.agent == .deepSeek && profile.effort == "off" ? "" : profile.effort }
        set { if newValue != effort { profile.effort = newValue } }
    }
}

// What is being typed for one agent. Every change of a profile stops what Agent is working on and asks anew, so words
// count once they are finished, and only those that can be used.
struct AgentDraft: Equatable {
    enum Field { case model, instructions }
    static let limit = 4000

    var model: String
    var instructions: String

    init(_ profile: AgentProfile) {
        model = profile.agent == .deepSeek && profile.model == "deepseek-flash" ? "" : profile.model
        instructions = profile.instructions
    }

    private func profile(_ field: Field, for agent: ReviewAgent) -> AgentProfile {
        switch field {
        case .model: AgentProfile(agent: agent, model: model.trimmingCharacters(in: .whitespacesAndNewlines))
        case .instructions:
            AgentProfile(agent: agent, instructions: instructions.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    func problem(_ field: Field, for agent: ReviewAgent) -> String? {
        do { try profile(field, for: agent).validate() } catch { return error.localizedDescription }
        return nil
    }

    func applied(to profile: AgentProfile) -> AgentProfile {
        var next = profile
        if problem(.model, for: profile.agent) == nil { next.model = self.profile(.model, for: profile.agent).model }
        if problem(.instructions, for: profile.agent) == nil {
            next.instructions = self.profile(.instructions, for: profile.agent).instructions
        }
        return next
    }
}

// Who answers when Agent is asked, and how. It is the same for guides, explanations and translations.
struct AgentSettings: View {
    @Bindable var preferences: Preferences
    // The height there is for it. Without one that is what the screen leaves to a window with a title bar.
    var room: CGFloat?
    // What cannot be used yet is kept as well, so nothing that was typed is lost by looking at another agent.
    @State private var drafts: [ReviewAgent: AgentDraft] = [:]
    @FocusState private var focus: AgentDraft.Field?

    private var agent: ReviewAgent { preferences.profile.agent }
    private var draft: AgentDraft { drafts[agent] ?? AgentDraft(preferences.profile) }

    var body: some View {
        Fitted(limit: room ?? (NSScreen.main?.visibleFrame.height ?? 800) - 40) { form }
            .onChange(of: focus) { commit() }
            .onDisappear(perform: commit)
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in commit() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                commit()
            }
    }

    private var form: some View {
        Form {
            Section {
                Picker("Agent", selection: choice) {
                    ForEach(ReviewAgent.allCases.filter(\.canRun), id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                model
                Picker("Effort", selection: $preferences.effort) {
                    ForEach(agent.effortChoices, id: \.value) { Text($0.title).tag($0.value) }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    note(agent.terms)
                    note(automatic)
                }
            }
            Section {
                editor
            } header: {
                Text("Instructions")
            } footer: {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    if let problem = draft.problem(.instructions, for: agent) { warning(problem) } else { note(scope) }
                    Spacer(minLength: 0)
                    if !draft.instructions.isEmpty {
                        let count = draft.instructions.count
                        note("\(count.formatted()) of \(AgentDraft.limit.formatted())").monospacedDigit().fixedSize()
                    }
                }
            }
            Section {
                Picker("Output language", selection: $preferences.language) {
                    ForEach(InsightLanguage.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            } footer: {
                note(
                    "Every agent writes in this language. Original follows the language of the change and turns translation off."
                )
            }
            Section {
                MCPCommand(title: "Commit", command: "bgit -C /path/to/repo mcp commit HEAD")
                MCPCommand(title: "Pull request", command: "bgit -C /path/to/repo mcp pr 42")
            } header: {
                Text("Other agents")
            } footer: {
                note(
                    "Antigravity and other MCP clients can review a change themselves and leave their notes here. Add one of these commands as a local MCP server. Each covers one change, and nothing is posted to GitHub."
                )
            }
        }
        .formStyle(.grouped)
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: 560)
    }

    private var choice: Binding<ReviewAgent> {
        Binding {
            agent
        } set: { choice in
            // A click on another agent leaves the field that is being typed in, and what is in it, to this one.
            commit()
            preferences.selectAgent(choice)
        }
    }

    @ViewBuilder private var model: some View {
        if agent.modelChoices.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                TextField("Model", text: text(\.model), prompt: Text("CLI default")).focused($focus, equals: .model)
                    .autocorrectionDisabled().onSubmit(commit)
                if let problem = draft.problem(.model, for: agent) { warning(problem) }
            }
        } else {
            Picker(
                "Model",
                selection: Binding {
                    draft.model
                } set: { model in
                    text(\.model).wrappedValue = model
                    commit()
                }
            ) {
                ForEach(agent.modelChoices, id: \.value) { Text($0.title).tag($0.value) }
            }
        }
    }

    private var editor: some View {
        TextEditor(text: text(\.instructions))
            .font(.system(size: 13)).lineSpacing(2)
            .scrollContentBackground(.hidden)
            .focused($focus, equals: .instructions)
            .padding(.horizontal, -5)
            .frame(height: 96)
            .overlay(alignment: .topLeading) {
                if draft.instructions.isEmpty {
                    Text("Focus on state ownership and cancellation. Keep notes short.")
                        .font(.system(size: 13)).foregroundStyle(.tertiary).allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityLabel("Instructions")
    }

    private var scope: String {
        agent == .codex
            ? "Codex also reads your global ~/.codex/AGENTS.md. Project instructions and skills are turned off."
            : "What \(agent.title) should look for, and how it should write."
    }

    private var automatic: String {
        "Guides prepared automatically always use DeepSeek Flash."
            + (preferences.profile == AgentProfile()
                ? "" : " They are only shown with DeepSeek selected and its settings unchanged.")
    }

    private func text(_ path: WritableKeyPath<AgentDraft, String> & Sendable) -> Binding<String> {
        Binding {
            draft[keyPath: path]
        } set: { value in
            var next = draft
            next[keyPath: path] = value
            drafts[agent] = next
        }
    }

    private func commit() {
        guard let draft = drafts[agent] else { return }
        let next = draft.applied(to: preferences.profile)
        if next != preferences.profile { preferences.profile = next }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(Color.muted).multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func warning(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(Color(nsColor: Theme.warning))
            .fixedSize(horizontal: false, vertical: true)
    }
}

// As high as what is in it, up to a limit from where on that scrolls.
private struct Fitted: SwiftUI.Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: size.width, height: min(size.height, limit))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

// A command to paste into another agent, which says for a moment that it was copied.
private struct MCPCommand: View {
    let title: String
    let command: String
    @State private var copies = 0
    @State private var isCopied = false

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 8) {
                Text(command).font(.system(size: 12, design: .monospaced)).foregroundStyle(Color.ink)
                    .textSelection(.enabled)
                Button(isCopied ? "Copied" : "Copy", systemImage: isCopied ? "checkmark" : "doc.on.doc") {
                    NSPasteboard.general.copy(command)
                    copies += 1
                }
                .labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: 12, weight: .medium))
                .foregroundStyle(isCopied ? Color.added : Color.muted)
                .frame(width: 18, height: 18).contentShape(.rect)
                .help("Copy")
            }
        }
        .task(id: copies) {
            guard copies > 0 else { return }
            isCopied = true
            try? await Task.sleep(for: .seconds(1.4))
            if !Task.isCancelled { isCopied = false }
        }
    }
}

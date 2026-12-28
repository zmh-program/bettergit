import Foundation
import Testing

import class SwiftUI.NSHostingController

@testable import BetterGitApp
@testable import BetterGitCore

@Test func everyChoiceForAnAgentCanBeUsed() throws {
    for agent in ReviewAgent.allCases where agent.canRun {
        let efforts = agent.effortChoices.map(\.value)
        #expect(efforts.first == "" && Set(efforts).count == efforts.count)
        #expect(Set(agent.effortChoices.map(\.title)).count == efforts.count)
        for effort in efforts {
            for model in agent.modelChoices.map(\.value) + [""] {
                try AgentProfile(agent: agent, model: model, effort: effort).validate()
            }
        }
        // Nothing that an agent supports is left out. For DeepSeek, off is what it does when nothing is said.
        #expect(Set(agent.efforts).subtracting(efforts) == (agent == .deepSeek ? ["off"] : []))
    }
}

// Guides that are prepared in the background are kept under the profile nobody changed.
@Test @MainActor func goingBackToTheFirstChoicesIsTheUnchangedProfile() async throws {
    try await withStore { store in
        let preferences = Preferences(store: store)
        preferences.effort = "high"
        #expect(preferences.profile.effort == "high")
        preferences.effort = ""
        #expect(preferences.profile == AgentProfile())
        preferences.profile.effort = "off"
        #expect(preferences.effort == "")
        preferences.profile = AgentProfile(model: "deepseek-flash")
        #expect(AgentDraft(preferences.profile).applied(to: preferences.profile) == AgentProfile())
        preferences.agent = .codex
        #expect(preferences.agent == .codex && preferences.effort == "")
        preferences.agent = .external
        #expect(preferences.agent == .codex)
    }
}

@Test @MainActor func theSettingsAreAsHighAsTheyNeedAndNoHigherThanTheScreen() async throws {
    try await withStore { store in
        let preferences = Preferences(store: store)
        @MainActor func height(within room: CGFloat) -> CGFloat {
            NSHostingController(rootView: AgentSettings(preferences: preferences, room: room))
                .sizeThatFits(in: NSSize(width: 2000, height: 4000)).height
        }
        let full = height(within: 3000)
        #expect(full > 400 && full < 1000 && height(within: full) == full && height(within: 400) == 400)
    }
}

@Test func whatIsTypedCountsAsFarAsItCanBeUsed() {
    let saved = AgentProfile(agent: .codex, model: "first", effort: "high", instructions: "Be brief.")
    var draft = AgentDraft(saved)
    #expect(draft.applied(to: saved) == saved)
    draft.model = " gpt-next "
    draft.instructions = "Check cancellation.\n\n"
    let next = draft.applied(to: saved)
    #expect(next == AgentProfile(agent: .codex, model: "gpt-next", effort: "high", instructions: "Check cancellation."))

    // One field that cannot be used does not keep the other from being saved.
    draft.model = "two words"
    #expect(draft.problem(.model, for: .codex) != nil && draft.problem(.instructions, for: .codex) == nil)
    #expect(draft.applied(to: saved).model == "first")
    #expect(draft.applied(to: saved).instructions == "Check cancellation.")
    draft.instructions = String(repeating: "a", count: AgentDraft.limit + 1)
    #expect(draft.problem(.instructions, for: .codex) != nil && draft.applied(to: saved) == saved)
    draft.instructions.removeLast()
    #expect(draft.problem(.instructions, for: .codex) == nil)
}

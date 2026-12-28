import Foundation
import Synchronization
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

@MainActor @Test func externalReviewReceivedWhileAwayIsReadOnReturn() async throws {
    let value = Mutex("First")
    var fixture = Fixture()
    fixture.remembered = { _ in Insight(summary: value.withLock { $0 }) }
    let page = try await Page.open(.pull(1), backend: fixture)
    let question = try #require(page.guide(in: .english))
    let token = try #require(question.request.notificationID)
    let insights = Insights(backend: fixture)
    insights.recall(question)
    try await reach { insights.answer(to: question.topic)?.summary == "First" }
    value.withLock { $0 = "Revised" }
    insights.invalidateExternal(token)
    insights.recall(question)
    #expect(insights.answer(to: question.topic)?.summary == "First")
    try await reach { insights.answer(to: question.topic)?.summary == "Revised" }
}

@MainActor @Test func agentSettingsRememberSeparateProfilesAndOneLanguage() async throws {
    try await withStore { store in
        let settings = Preferences(store: store)
        #expect(settings.profile == AgentProfile())
        settings.language = .simplifiedChinese
        settings.selectAgent(.codex)
        settings.profile.effort = "high"
        settings.profile.model = "custom"
        settings.profile.instructions = "Prioritize state restoration."
        let first = settings.profile
        settings.selectAgent(.claude)
        #expect(settings.profile == AgentProfile(agent: .claude))
        settings.profile.effort = "max"
        settings.language = .japanese
        let restored = Preferences(store: store)
        #expect(restored.profile == settings.profile)
        restored.selectAgent(.codex)
        #expect(restored.profile == first)
        #expect(restored.language == .japanese)
        restored.selectAgent(.external)
        #expect(restored.profile == first)
    }
}

@MainActor @Test func switchingAgentsDropsLateResultsAndRestoresWarmSnapshotsOnlyForDefaultProfile() async throws {
    var fixture = Fixture()
    fixture.answer = { input, _ in
        if input.profile.agent == .codex {
            await ToolReview.progress?(Insight(summary: "Reading"))
            try? await Task.sleep(for: .milliseconds(240))
            await ToolReview.progress?(Insight(summary: "Stale draft"))
            return Insight(summary: "Stale final")
        }
        try await Task.sleep(for: .milliseconds(10))
        return Insight(summary: input.profile.agent.title)
    }
    let page = try await Page.open(.pull(1), backend: fixture)
    let question = try #require(page.guide(in: .english))
    let insights = Insights(backend: fixture)
    insights.configure(.init(agent: .codex))
    insights.recall(question)
    let revision = try #require(question.warmRevision)
    insights.deliver(Insight(summary: "Wrong profile"), for: revision)
    #expect(insights.answer(to: question.topic) == nil)
    insights.ask(question)
    try await reach { insights.answer(to: question.topic)?.summary == "Reading" }
    #expect(insights.isRunning(question.topic))
    insights.configure(.init(agent: .claude))
    insights.ask(question)
    try await reach { insights.answer(to: question.topic)?.summary == "Claude Code" }
    try await Task.sleep(for: .milliseconds(300))
    #expect(insights.answer(to: question.topic)?.summary == "Claude Code")
    insights.configure(.init())
    insights.recall(question)
    insights.deliver(Insight(summary: "Warm"), for: revision)
    #expect(insights.answer(to: question.topic)?.summary == "Warm")
}

@MainActor @Test func stoppingDuringARefreshRestoresTheCompleteCachedReview() async throws {
    var fixture = Fixture()
    fixture.remembered = { _ in Insight(summary: "Saved") }
    fixture.answer = { _, _ in
        await ToolReview.progress?(Insight(summary: "Streaming"))
        try await Task.sleep(for: .seconds(2))
        return Insight(summary: "Finished")
    }
    let page = try await Page.open(.pull(1), backend: fixture)
    let question = try #require(page.guide(in: .english))
    let insights = Insights(backend: fixture)
    insights.recall(question)
    try await reach { insights.answer(to: question.topic)?.summary == "Saved" }
    insights.ask(question, again: true)
    try await reach { insights.answer(to: question.topic)?.summary == "Streaming" }
    insights.stop(question.topic)
    #expect(insights.answer(to: question.topic)?.summary == "Saved")
    #expect(!insights.isRunning(question.topic))
}

import Foundation
import Testing

@testable import BetterGitCore

@Test func deepSeekReviewProfileUsesOnlyTheSessionToolServer() throws {
    let session = UUID()
    let helper = URL(fileURLWithPath: "/tmp/Better Git.app/Contents/Helpers/bettergit")
    let patch = try DeepSeekTools.overlay(
        credentials: "/tmp/fake", model: "deepseek-v4-pro", effort: "high", helper: helper, session: session)
    let rows = try #require(try JSONSerialization.jsonObject(with: patch) as? [[String: Any]])
    let additions = rows.compactMap { $0["insert"] as? [[String: Any]] }.flatMap { $0 }
    #expect(additions.count == 1)
    #expect(additions.first?["name"] as? String == "@deepseek-ai/dsh-mcp-client")
    let server = try #require(additions.first?["config"] as? [String: Any])
    #expect(server["serverName"] as? String == "bettergit")
    #expect(server["transport"] as? String == "stdio")
    #expect(server["command"] as? String == helper.path)
    #expect(server["args"] as? [String] == ["mcp", "--session", session.uuidString])
    #expect(server["failOnStartupError"] as? Bool == true)
    let disabled = rows.filter { $0["disabled"] as? Bool == true }.compactMap { $0["id"] as? String }
    for name in ["tool-fs", "tool-bash", "tool-web", "mcp-resources", "agent-instructions", "tool-plugin-manager"] {
        #expect(disabled.contains(name))
    }
    let model = rows.first { $0["id"] as? String == "agent-default-model" }?["config"] as? [String: Any]
    let options = rows.first { $0["id"] as? String == "llm-deepseek" }?["config"] as? [String: Any]
    #expect(model?["model"] as? String == "deepseek-v4-pro")
    #expect(options?["thinking"] as? String == "enabled")
    #expect(options?["reasoningEffort"] as? String == "high")
    #expect(!String(decoding: patch, as: UTF8.self).contains("JSON only"))
}

@Test func deepSeekReviewRejectsUnsupportedSettings() throws {
    let helper = URL(fileURLWithPath: "/tmp/bettergit")
    for (model, effort) in [("deepseek-flash", "unsupported"), ("other", "off")] {
        #expect(throws: ReaderError.self) {
            try DeepSeekTools.overlay(
                credentials: "/tmp/fake", model: model, effort: effort, helper: helper, session: UUID())
        }
    }
    let patch = try DeepSeekTools.overlay(
        credentials: "/tmp/fake", model: nil, effort: nil, helper: helper, session: UUID())
    let rows = try #require(try JSONSerialization.jsonObject(with: patch) as? [[String: Any]])
    let options = rows.first { $0["id"] as? String == "llm-deepseek" }?["config"] as? [String: Any]
    #expect(options?["thinking"] as? String == "disabled")
    #expect(options?["reasoningEffort"] as? String == "off")
}

@Test func deepSeekReviewAcceptsOnlyPairedBetterGitToolEvents() throws {
    let call = #"{"type":"tool_call","callId":"abc","tool":"mcp__bettergit__read_diff"}"#
    let result = #"{"type":"tool_result","callId":"abc","status":"completed","result":"code"}"#
    let final = #"{"type":"final","reason":{"kind":"completed"},"text":"**Review**"}"#
    let valid = Data([call, result, final].joined(separator: "\n").utf8)
    #expect(try DSH.decode(valid, status: 0, reviewTools: true) == "**Review**")
    #expect(throws: ReaderError.self) { try DSH.decode(valid, status: 0) }
    for events in [
        [call, final], [result, final], [call, call, result, final],
        [call.replacingOccurrences(of: "bettergit", with: "foreign"), result, final],
        [call, result.replacingOccurrences(of: "abc", with: "xyz"), final],
        [final, call, result],
    ] {
        let data = Data(events.joined(separator: "\n").utf8)
        #expect(throws: ReaderError.self) { try DSH.decode(data, status: 0, reviewTools: true) }
    }
}

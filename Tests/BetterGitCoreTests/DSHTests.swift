import AppKit
import Foundation
import Testing

@testable import BetterGitCore

@Test(arguments: ["INVALID_API_KEY", "RATE_LIMIT", "UNKNOWN"])
func agentFailuresUseTheProductName(code: String) throws {
    let event = #"{"type":"final","reason":{"kind":"failed","error":{"code":"\#(code)"}}}"#
    do {
        _ = try DSH.decode(Data(event.utf8), status: 1)
        Issue.record("An unsuccessful request was accepted.")
    } catch let error as ReaderError {
        #expect(error.localizedDescription.contains("Agent"))
        #expect(!error.localizedDescription.localizedCaseInsensitiveContains("dsh"))
    }
}

@Test func acceptsOnlyCleanFinalDshAnswers() throws {
    let final = #"{"type":"final","reason":{"kind":"completed"},"text":"ok"}"#
    let progress = #"{"type":"thinking","text":"private"}"#
    #expect(try DSH.decode(Data((progress + "\n" + final).utf8), status: 0) == "ok")
    for event in ["tool_call", "tool_result", "unrecognized"] {
        let data = Data(("{\"type\":\"\(event)\"}\n" + final).utf8)
        #expect(throws: ReaderError.self) { try DSH.decode(data, status: 0) }
    }
    #expect(throws: ReaderError.self) { try DSH.decode(Data(final.utf8), status: 1) }
    #expect(throws: ReaderError.self) { try DSH.decode(Data(progress.utf8), status: 0) }
    #expect(throws: ReaderError.self) { try DSH.decode(Data((final + "\n" + final).utf8), status: 0) }
}

@Test func dshTimeoutAndCancellationStopChildren() async throws {
    let sleeper = Process()
    sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
    sleeper.arguments = ["25"]
    await #expect(throws: ReaderError.self) { try await DSH.invoke(sleeper, timeout: 0.15) }
    #expect(!sleeper.isRunning)
    let second = Process()
    second.executableURL = URL(fileURLWithPath: "/bin/sleep")
    second.arguments = ["25"]
    let job = Task { try await DSH.invoke(second, timeout: 15) }
    for _ in 0..<250 where !second.isRunning { try await Task.sleep(for: .milliseconds(10)) }
    #expect(second.isRunning)
    job.cancel()
    _ = await job.result
    #expect(!second.isRunning)
}

@Test func dshProfileOmitsToolsAndHomeInstructions() throws {
    let bytes = try DSH.overlay(credentials: "/tmp/not a real store.yml")
    let rows = try #require(try JSONSerialization.jsonObject(with: bytes) as? [[String: Any]])
    let disabled = Set(rows.filter { $0["disabled"] as? Bool == true }.compactMap { $0["id"] as? String })
    for id in [
        "tool-bash", "tool-pwsh", "tool-fs", "tool-web", "tool-fs-search", "tool-subagent", "tool-workflow",
        "tool-skill", "agent-instructions", "session-title-llm", "llm-retry", "plan-mode", "mcp-resources",
    ] {
        #expect(disabled.contains(id))
    }
}

@Test func dshDoesNotKeepRunningAfterTheApplicationQuits() async throws {
    let center = NotificationCenter()
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "/bin/sleep")
    child.arguments = ["25"]
    let job = Task { try await DSH.invoke(child, timeout: 5, notifications: center) }
    for _ in 0..<250 where !child.isRunning { try await Task.sleep(for: .milliseconds(10)) }
    #expect(child.isRunning)
    center.post(name: NSApplication.willTerminateNotification, object: nil)
    for _ in 0..<100 where child.isRunning { try await Task.sleep(for: .milliseconds(10)) }
    #expect(!child.isRunning)
    job.cancel()
    _ = await job.result
}

@Test func dshWillNotMigrateTheOriginalCredentialStore() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let old = Data("DEEPSEEK_API_KEY: fake-for-testing\n".utf8)
    try old.write(to: file)
    #expect(throws: ReaderError.self) { try DSH.validateStore(file) }
    #expect(try Data(contentsOf: file) == old)
    try Data("# Managed store\nversion: 1\nrefs: {}\n".utf8).write(to: file)
    try DSH.validateStore(file)
}

@Test func dshCountsOnlyCompletedStepUsageOnce() throws {
    let report = #"""
        {"type":"status","phase":"step_start","usage":{"inputTokens":100,"outputTokens":1}}
        {"type":"status","phase":"step_end","usage":{"inputTokens":100,"outputTokens":12,"cacheReadTokens":25,"cacheWriteTokens":0,"totalTokens":137}}
        {"type":"status","phase":"step_end","usage":{"inputTokens":55,"outputTokens":8,"cacheReadTokens":50,"cacheWriteTokens":1,"totalTokens":114}}
        {"type":"final","reason":{"kind":"completed"},"text":"ok"}
        """#
    let meter = DSH.Meter()
    _ = try DSH.$meter.withValue(meter) { try DSH.decode(Data(report.utf8), status: 0) }
    let usage = try #require(meter.value)
    #expect(usage.input == 231 && usage.hit == 75 && usage.output == 20)
    let unknown = #"{"type":"status","phase":"step_end"}"# + "\n" + report
    _ = try DSH.$meter.withValue(meter) { try DSH.decode(Data(unknown.utf8), status: 0) }
    #expect(meter.value == nil)
}

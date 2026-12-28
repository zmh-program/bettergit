import Foundation
import Testing

@testable import BetterGitCore

private let reviewHelper = URL(fileURLWithPath: #"/Applications/Better "Git".app/Contents/Helpers/bgit"#)

@Test func codexReviewUsesOneExplicitServerAndNoShell() throws {
    let id = UUID()
    let plan = try AgentRunner.invocation(.codex, model: "gpt-5.4", effort: "high", helper: reviewHelper, session: id)
    let args = plan.arguments
    #expect(plan.name == "codex")
    #expect(args.first == "exec" && args.last == "-")
    #expect(args.contains("--ignore-user-config") && args.contains("--ignore-rules"))
    #expect(args.contains("--ephemeral") && args.contains("--strict-config"))
    #expect(args.contains("read-only") && args.contains(#"approval_policy="never""#))
    #expect(args.contains(#"model_reasoning_effort="high""#) && args.contains("gpt-5.4"))
    for feature in ["shell_tool", "unified_exec", "view_image", "plugins", "hooks", "apps", "computer_use"] {
        #expect(zip(args, args.dropFirst()).contains { $0 == "--disable" && $1 == feature })
    }
    let servers = args.filter { $0.contains("mcp_servers") }
    #expect(servers.count == 1)
    let server = try #require(servers.first)
    #expect(
        server.hasPrefix(#"mcp_servers.bettergit={command="/Applications/Better \"Git\".app/Contents/Helpers/bgit""#))
    #expect(server.contains(#"args=["mcp","--session","\#(id.uuidString)"]"#))
    #expect(server.contains(#"default_tools_approval_mode="approve""#))
    #expect(!plan.environment.keys.contains("DEEPSEEK_API_KEY"))
}

@Test func claudeReviewRestrictsToolsAndPassesEffort() throws {
    let id = UUID()
    let plan = try AgentRunner.invocation(.claude, model: "opus", effort: "max", helper: reviewHelper, session: id)
    let args = plan.arguments
    #expect(plan.name == "claude" && args.contains("--print"))
    #expect(args.contains("--strict-mcp-config") && args.contains("--restricted"))
    #expect(args.contains("--no-session-persistence"))
    #expect(!args.contains("bypassPermissions"))
    #expect(plan.environment["CLAUDE_CODE_EFFORT_LEVEL"] == "max")
    for (flag, value) in [
        "--tools": "", "--permission-mode": "dontAsk", "--allowedTools": "mcp__bettergit__*",
        "--model": "opus", "--effort": "max",
    ] {
        #expect(zip(args, args.dropFirst()).contains { $0 == flag && $1 == value })
    }
    let index = try #require(args.firstIndex(of: "--mcp-config"))
    struct Config: Decodable {
        struct Server: Decodable {
            let command: String
            let args: [String]
        }
        let mcpServers: [String: Server]
    }
    let settings = try JSONDecoder().decode(Config.self, from: Data(args[index + 1].utf8))
    #expect(settings.mcpServers.count == 1)
    #expect(settings.mcpServers["bettergit"]?.command == reviewHelper.path)
    #expect(settings.mcpServers["bettergit"]?.args == ["mcp", "--session", id.uuidString])
}

@Test func runnerRejectsUnknownCapabilitiesAndArguments() throws {
    for agent in [ReviewAgent.deepSeek, .external, .antigravity] {
        #expect(throws: ReaderError.self) {
            try AgentRunner.invocation(agent, model: nil, effort: nil, helper: reviewHelper, session: UUID())
        }
    }
    for model in ["--debug", "bad key", "m\0oops", "x\n--trust", String(repeating: "a", count: 129)] {
        #expect(throws: ReaderError.self) {
            try AgentRunner.invocation(.codex, model: model, effort: nil, helper: reviewHelper, session: UUID())
        }
    }
    #expect(throws: ReaderError.self) {
        try AgentRunner.invocation(.claude, model: nil, effort: "other", helper: reviewHelper, session: UUID())
    }
    let plan = try AgentRunner.invocation(.codex, model: "", effort: "", helper: reviewHelper, session: UUID())
    #expect(!plan.arguments.contains("--model"))
    #expect(!plan.arguments.contains(where: { $0.contains("model_reasoning_effort") }))
}

private func runFixture(_ script: String, input: String = "", timeout: TimeInterval = 5) async throws -> String {
    let settings = AgentRunner.Invocation(
        name: "fixture", arguments: ["-c", script], environment: ["PATH": "/usr/bin:/bin"])
    return try await AgentRunner.invoke(
        settings, executable: URL(fileURLWithPath: "/bin/sh"), prompt: input, timeout: timeout)
}

@Test func reviewRunnerFeedsStdinAndBoundsOutputAndErrors() async throws {
    let words = "This stays off the command line: $(echo untouched)\n" + String(repeating: "a", count: 160_000)
    let result = try await runFixture("test ! -e prompt && cat", input: words)
    #expect(result == words)
    await #expect(throws: ReaderError.self) { try await runFixture("echo misleading; exit 3") }
    await #expect(throws: ReaderError.self) { try await runFixture("head -c 2000001 /dev/zero") }
    await #expect(throws: ReaderError.self) { try await runFixture("sleep 5", timeout: 0.1) }
}

@Test func cancellingReviewStopsTheCLIAndItsHelper() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let task = Task {
        try await runFixture(#"read -r path; sleep 10 & echo $! > "$path"; wait"#, input: url.path + "\n")
    }
    defer { task.cancel() }
    var child: Int32?
    for _ in 0..<150 {
        if let data = try? String(contentsOf: url, encoding: .utf8) {
            child = Int32(data.trimmingCharacters(in: .whitespacesAndNewlines))
            if child != nil { break }
        }
        try await Task.sleep(for: .milliseconds(20))
    }
    let pid = try #require(child)
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    for _ in 0..<100 where kill(pid, 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(kill(pid, 0) == -1)
}

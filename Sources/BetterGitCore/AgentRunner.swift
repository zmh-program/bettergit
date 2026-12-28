import AppKit
import Foundation
import Synchronization

enum AgentRunner {
    struct Invocation: Sendable {
        let name: String
        let arguments: [String]
        let environment: [String: String]
    }

    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .utility
        return queue
    }()

    static func run(
        _ agent: ReviewAgent, model: String?, effort: String?, helper: URL, session: UUID, prompt: String
    ) async throws -> String {
        try Task.checkCancellation()
        let invocation = try invocation(agent, model: model, effort: effort, helper: helper, session: session)
        let paths = invocation.environment["PATH", default: ""].split(separator: ":")
        guard let path = paths.map({ "\($0)/\(invocation.name)" }).first(where: FileManager.default.isExecutableFile)
        else { throw ReaderError("Install \(agent.title) and sign in to its CLI before using it.") }
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            throw ReaderError("Better Git could not find its review helper. Rebuild the app.")
        }
        return try await invoke(invocation, executable: URL(fileURLWithPath: path), prompt: prompt)
    }

    static func invocation(
        _ agent: ReviewAgent, model: String?, effort: String?, helper: URL, session: UUID
    ) throws -> Invocation {
        guard helper.isFileURL, helper.path.hasPrefix("/"), !helper.path.utf8.contains(0) else {
            throw ReaderError("Invalid review helper.")
        }
        let model = model?.isEmpty == false ? model : nil
        let effort = effort?.isEmpty == false ? effort : nil
        try AgentProfile(agent: agent, model: model ?? "", effort: effort ?? "").validate()

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let paths = [
            home + "/.local/bin", home + "/Library/pnpm", "/opt/homebrew/bin", "/usr/local/bin",
            "/usr/bin", "/bin", "/usr/sbin", "/sbin",
        ]
        var env = ["HOME": home, "PATH": paths.joined(separator: ":"), "LANG": "en_US.UTF-8"]
        let serverArgs = ["mcp", "--session", session.uuidString]
        var args: [String]
        switch agent {
        case .codex:
            // Keep the CLI login in its own home. Session flags never rewrite the user's settings.
            args = [
                "exec", "--ignore-user-config", "--ignore-rules", "--ephemeral", "--skip-git-repo-check",
                "--strict-config", "--sandbox", "read-only", "--color", "never",
                "-c", #"approval_policy="never""#, "-c", #"web_search="disabled""#,
                "-c", "project_doc_max_bytes=0", "-c", "skills.include_instructions=false",
                "-c", "include_environment_context=false", "-c", "features.skip_host_skill_discovery=true",
            ]
            for feature in [
                "shell_tool", "unified_exec", "plugins", "hooks", "apps", "browser_use", "computer_use",
                "multi_agent", "multi_agent_v2", "memories", "goals", "image_generation", "code_mode", "view_image",
            ] {
                args += ["--disable", feature]
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            let binary = String(decoding: try encoder.encode(helper.path), as: UTF8.self)
            let parameters = String(decoding: try encoder.encode(serverArgs), as: UTF8.self)
            args += [
                "-c",
                "mcp_servers.bettergit={command=\(binary),args=\(parameters),required=true,default_tools_approval_mode=\"approve\"}",
            ]
            if let model { args += ["--model", model] }
            if let effort { args += ["-c", "model_reasoning_effort=\"\(effort)\""] }
            args += ["-"]
        case .claude:
            let server: [String: Any] = ["type": "stdio", "command": helper.path, "args": serverArgs]
            let json = try JSONSerialization.data(withJSONObject: ["mcpServers": ["bettergit": server]])
            args = [
                "--print", "--output-format", "text", "--no-session-persistence", "--disable-slash-commands",
                "--restricted", "--tools", "", "--strict-mcp-config", "--mcp-config",
                String(decoding: json, as: UTF8.self),
                "--permission-mode", "dontAsk", "--permission-prompts", "none", "--allowedTools", "mcp__bettergit__*",
                "--settings", #"{"disableAllHooks":true,"enableArtifact":false,"autoMemoryEnabled":false}"#,
            ]
            if let model { args += ["--model", model] }
            if let effort {
                args += ["--effort", effort]
                env["CLAUDE_CODE_EFFORT_LEVEL"] = effort
            }
            env["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
            env["DISABLE_AUTOUPDATER"] = "1"
        case .antigravity, .external:
            throw ReaderError("Connect this agent to Better Git through its external MCP client.")
        case .deepSeek:
            throw ReaderError("DeepSeek uses its own review runtime.")
        }
        return Invocation(name: agent.rawValue, arguments: args, environment: env)
    }

    static func invoke(
        _ invocation: Invocation, executable: URL, prompt: String, timeout: TimeInterval = 300
    ) async throws -> String {
        let process = Process()
        let stopped = Mutex(false)
        let observer = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: nil
        ) { _ in
            stopped.withLock { $0 = true }
            terminate(process)
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let result: String = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.addOperation {
                    continuation.resume(
                        with: Result {
                            try execute(process, invocation, executable: executable, prompt: prompt, timeout: timeout) {
                                stopped.withLock { $0 }
                            }
                        })
                }
            }
        } onCancel: {
            stopped.withLock { $0 = true }
        }
        try Task.checkCancellation()
        return result
    }

    // Foundation starts the CLI in a new process group. End its MCP helper on quit or cancellation.
    private static func terminate(_ process: Process) {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        if pid > 1 { kill(getpgid(pid) == pid ? -pid : pid, SIGKILL) }
    }

    private static func execute(
        _ process: Process,
        _ invocation: Invocation, executable: URL, prompt: String, timeout: TimeInterval, cancelled: () -> Bool
    ) throws -> String {
        guard !cancelled() else { throw CancellationError() }
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent("bettergit-agent-\(UUID())")
        try files.createDirectory(
            at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: directory) }
        let input = directory.appendingPathComponent("prompt")
        try Data(prompt.utf8).write(to: input)
        let handle = try FileHandle(forReadingFrom: input)
        defer { try? handle.close() }
        try files.removeItem(at: input)

        process.executableURL = executable
        process.currentDirectoryURL = directory
        process.arguments = invocation.arguments
        process.environment = invocation.environment
        process.standardInput = handle
        process.standardError = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        let fd = output.fileHandleForReading.fileDescriptor
        let failed = ReaderError(
            "Check your \(invocation.name) CLI version, sign-in, model and effort, then try again.")
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw failed }
        try process.run()
        defer { terminate(process) }
        let deadline = ContinuousClock.now + .seconds(timeout)
        var result = Data()
        var bytes = [UInt8](repeating: 0, count: 32_768)
        while true {
            guard !cancelled() else { throw CancellationError() }
            guard ContinuousClock.now < deadline else { throw ReaderError("Agent timed out. Try a smaller review.") }
            let count = read(fd, &bytes, bytes.count)
            if count > 0 {
                guard result.count + count <= 2_000_000 else { throw ReaderError("The Agent response was too long.") }
                result.append(contentsOf: bytes.prefix(count))
            } else if count == 0 {
                if !process.isRunning { break }
                Thread.sleep(forTimeInterval: 0.05)
            } else if errno == EAGAIN {
                var event = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                _ = poll(&event, 1, 50)
            } else if errno != EINTR {
                throw failed
            }
        }
        guard process.terminationStatus == 0, let text = String(data: result, encoding: .utf8) else { throw failed }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

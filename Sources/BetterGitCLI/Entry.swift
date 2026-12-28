import AppKit
import BetterGitCore

@main
struct BetterGitCLI {
    static let usage = """
        Open a read-only view in Better Git on this Mac.

        bettergit
        bettergit DIRECTORY
        bettergit [-C directory] [open] GITHUB_URL
        bettergit [-C directory] open [directory]
        bettergit [-C directory] pr NUMBER [NUMBER ...]
        bettergit [-C directory] pr NUMBER --commit SHA
        bettergit [-C directory] commit REV [REV ...]
        bettergit [-C directory] file PATH [--ref REV]
        bettergit [-C directory] worktree [directory]

        bettergit [-C directory] mcp commit REV
        bettergit [-C directory] mcp pr NUMBER [--commit SHA]

        Connect an external agent to a local MCP server on stdin and stdout.
        Use one fixed review per server. Tools read committed changes and save
        local annotations, links, priorities, translations and summaries.
        open_review shows the change in Better Git. Nothing is posted to GitHub.

        bettergit [-C directory] warm pr NUMBER ... [--language CODE] [--refresh] [--json]
                                  [--agent deepseek|codex|claude] [--model NAME] [--effort LEVEL]

        Prepare an Agent guide without opening a window. Requires GitHub access.
        On a cache miss or --refresh, Agent sends PR details and diff excerpts to the API and uses credits.
        Without an agent override this uses the existing DeepSeek Flash warmup.
        --agent uses that agent's settings, including custom instructions, and your CLI account.
        --json prints one snapshot per line. Languages default to the app setting (zh-Hans).
        Supported codes: zh-Hans, zh-Hant, en, ja, ko, es, fr, de, pt, original.

        With no arguments, launch or focus the app. Use bettergit . for the current project.
        Commands default to the current directory. --repo is an alias for -C.
        Paths are relative to that directory. Files default to HEAD.
        Paste a GitHub PR, PR commit, commit or file URL to open it locally.
        URLs match the current repository, then a unique project in Better Git.
        Use -C for a specific clone. File links use local Git refs and objects.
        PR commit IDs accept unique prefixes of at least four hex digits.
        Selections preserve input order and omit duplicates.
        Temporary opens leave your project list unchanged.

        Exit status: 0 success, 1 operation failed, 2 invalid arguments.
        """

    static func fail(_ message: String, status: Int32 = 1) -> Never {
        FileHandle.standardError.write(Data("bettergit: \(message)\n".utf8))
        exit(status)
    }

    static var appURL: URL? {
        guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
        var parent = executable.deletingLastPathComponent()
        while parent.path != "/" {
            if parent.pathExtension == "app" {
                return Bundle(url: parent)?.bundleIdentifier == "local.bettergit.app" ? parent : nil
            }
            if parent.lastPathComponent == ".build" {
                let candidate = parent.deletingLastPathComponent().appendingPathComponent("Better Git.app")
                return Bundle(url: candidate)?.bundleIdentifier == "local.bettergit.app" ? candidate : nil
            }
            parent.deleteLastPathComponent()
        }
        return nil
    }

    @MainActor static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["-h"] || args == ["--help"] || args == ["help"] {
            print(usage)
            return
        }
        let index = args.first == "-C" || args.first == "--repo" ? 2 : 0
        if args.indices.contains(index), args[index] == "mcp" {
            var target = args
            target.remove(at: index)
            if target.count == index + 1, ["--help", "-h"].contains(target[index]) {
                print(usage)
                return
            }
            do {
                let selected = UserDefaults(suiteName: "local.bettergit.app")?.string(forKey: "language")
                try await Reader.shared.serveReview(
                    arguments: target, language: selected.flatMap(InsightLanguage.init) ?? .simplifiedChinese
                ) { command in
                    guard let url = appURL else { throw CocoaError(.fileNoSuchFile) }
                    if let message = try await send(command, to: url) {
                        throw NSError(domain: "BetterGit", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
                    }
                }
                return
            } catch { fail(error.localizedDescription) }
        }
        do {
            if let command = try WarmCommand(args) {
                await warm(command)
                return
            }
        } catch { fail(error.localizedDescription, status: 2) }
        guard let appURL else { fail("Cannot locate Better Git.app. Run ./build.sh --install-cli.") }
        if args == ["--version"] {
            print(
                "bettergit",
                Bundle(url: appURL)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                    ?? "development")
            return
        }
        if args.isEmpty {
            do {
                _ = try await NSWorkspace.shared.openApplication(at: appURL, configuration: .init())
                return
            } catch { fail(error.localizedDescription) }
        }
        let command: ReaderCommand
        do { command = try ReaderCommand(args) } catch { fail(error.localizedDescription, status: 2) }
        do {
            if let error = try await send(command, to: appURL) { fail(error) }
        } catch {
            fail(error.localizedDescription)
        }
    }

    static func warm(_ command: WarmCommand) async {
        let repo: Repository
        do { repo = try await command.project() } catch { fail(error.localizedDescription) }
        let selected = UserDefaults(suiteName: "local.bettergit.app")?.string(forKey: "language")
        let language = command.language ?? selected.flatMap(InsightLanguage.init) ?? .simplifiedChinese
        let reader = Reader.shared
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var failed = false
        for number in command.numbers {
            do {
                let plan = try await reader.prepareWarm(
                    repo, number: number, language: language, profile: command.profile)
                let result = try await reader.warm(plan, refresh: command.refresh)
                var output = Data()
                if command.json {
                    output = try encoder.encode(result)
                } else {
                    let state = result.cached ? "cached" : "generated"
                    var line = "\(result.slug)#\(number) \(result.head.prefix(12)) \(state)"
                    if !result.cached, let usage = result.snapshot.usage {
                        line += " · \(usage.input) input (\(usage.hit) cached), \(usage.output) output tokens"
                    }
                    output = Data(line.utf8)
                }
                output.append(10)
                FileHandle.standardOutput.write(output)
            } catch {
                failed = true
                FileHandle.standardError.write(Data("bettergit: #\(number) \(error.localizedDescription)\n".utf8))
            }
        }
        if failed { exit(1) }
    }

    @MainActor static func send(_ command: ReaderCommand, to app: URL) async throws -> String? {
        let ticket = try LaunchTicket(command)
        defer { ticket.remove() }
        let config = NSWorkspace.OpenConfiguration()
        config.addsToRecentItems = false
        config.activates = true
        let process = try await NSWorkspace.shared.open([ticket.url], withApplicationAt: app, configuration: config)
        let deadline = ContinuousClock.now + .seconds(60)
        while ContinuousClock.now < deadline {
            if let reply = try ticket.response() { return reply.isEmpty ? nil : reply }
            if process.isTerminated { return "Better Git exited before opening the request." }
            try await Task.sleep(for: .milliseconds(25))
        }
        return "No response from Better Git within 60 seconds."
    }
}

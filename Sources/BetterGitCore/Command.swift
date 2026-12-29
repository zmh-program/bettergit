import Foundation
import Synchronization

enum ReaderError: LocalizedError, Sendable {
    case message(String)
    case network(Connectivity)

    init(_ message: String) { self = .message(message) }
    var errorDescription: String? {
        switch self {
        case .message(let message): message
        case .network(let error): error.rawValue
        }
    }
}

struct Output: Sendable {
    let data: Data
    let truncated: Bool
    var string: String { String(decoding: data, as: UTF8.self) }
    var value: String { string.hasSuffix("\n") ? String(string.dropLast()) : string }
    var binary: Bool { data.prefix(8192).contains(0) }
    var document: Document {
        if binary {
            return Document(text: "", binary: true, truncated: truncated)
        }
        let count = data.withUnsafeBytes { bytes in
            var column = 0
            var lines = 0
            for (index, byte) in bytes.bindMemory(to: UInt8.self).enumerated() {
                if byte == 10 {
                    column = 0
                    lines += 1
                } else {
                    column += 1
                }
                if column > 32768 || lines > 50000 { return index }
            }
            return data.count
        }
        return Document(
            text: String(decoding: data.prefix(count), as: UTF8.self), binary: false,
            truncated: truncated || count < data.count)
    }
}

enum Command {
    private static let local = queue(limit: 6)
    private static let network = queue(limit: 3)
    private static let measurements = queue(limit: 2, quality: .utility)
    private static func queue(limit: Int, quality: QualityOfService = .userInitiated) -> OperationQueue {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = limit
        queue.qualityOfService = quality
        return queue
    }
    static let ghPath = [
        "/opt/homebrew/bin/gh", "/usr/local/bin/gh",
        FileManager.default.homeDirectoryForCurrentUser.path + "/.local/bin/gh", "/usr/bin/gh",
    ].first(where: FileManager.default.isExecutableFile)
    static let limit = 2 * 1024 * 1024
    static let gitOptions = [
        "--no-optional-locks", "--literal-pathspecs", "--no-pager", "-c", "core.fsmonitor=false", "-c",
        "core.hooksPath=/dev/null", "-c", "core.quotePath=false", "-c", "log.showSignature=false", "-c",
        "submodule.recurse=false", "-c", "diff.ignoreSubmodules=dirty",
    ]
    static func git(
        _ dir: String, _ args: [String], cap: Int = 48 * 1024 * 1024, online: Bool = false, measurement: Bool = false
    ) async throws
        -> Output
    {
        let result = try await run(
            "/usr/bin/git", ["-C", dir] + gitOptions + args, cap: cap, online: online, measurement: measurement)
        if result.truncated && cap > limit {
            throw ReaderError("Git output exceeded the metadata limit. Narrow the comparison.")
        }
        return result
    }
    static func run(
        _ executable: String, _ args: [String], cap: Int, online: Bool = false, measurement: Bool = false,
        allowNoMatches: Bool = false, input: Data? = nil
    )
        async throws -> Output
    {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        env["LC_ALL"] = "C"
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_NO_LAZY_FETCH"] = "1"
        env["GIT_ALLOW_PROTOCOL"] = online ? "https" : ""
        if online && executable == "/usr/bin/git" {
            env["GIT_CONFIG_GLOBAL"] = "/dev/null"
            env["GIT_CONFIG_NOSYSTEM"] = "1"
        }
        env["GH_PROMPT_DISABLED"] = "1"
        env["GH_NO_UPDATE_NOTIFIER"] = "1"
        env["GH_HOST"] = "github.com"
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
        process.environment = env
        if let input {
            // Prefill a short request before spawning, so the child cannot stall waiting
            // for stdin while the reader is draining stdout (or vice versa).
            guard input.count <= 4096 else { throw ReaderError("Git request too large.") }
            let feed = Pipe()
            try feed.fileHandleForWriting.write(contentsOf: input)
            try feed.fileHandleForWriting.close()
            process.standardInput = feed.fileHandleForReading
        } else {
            process.standardInput = FileHandle.nullDevice
        }
        let diagnostics = online ? NetworkDiagnostics() : nil
        if let diagnostics {
            process.standardError = diagnostics.pipe
        } else {
            process.standardError = FileHandle.nullDevice
        }
        let pipe = Pipe()
        process.standardOutput = pipe
        let cancelled = Mutex(false)
        let queue = online ? network : (measurement ? measurements : local)
        let output: Output = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.addOperation { [process] in
                    guard !cancelled.withLock({ $0 }) else { return continuation.resume(throwing: CancellationError()) }
                    do {
                        let exit = DispatchSemaphore(value: 0)
                        process.terminationHandler = { _ in exit.signal() }
                        try process.run()
                        diagnostics?.start()
                        if cancelled.withLock({ $0 }) && process.isRunning { process.terminate() }
                        DispatchQueue.global().asyncAfter(deadline: .now() + (online ? 65 : 20)) { [weak process] in
                            if let process, process.isRunning { process.terminate() }
                        }
                        var data = Data()
                        let handle = pipe.fileHandleForReading
                        while data.count <= cap,
                            let chunk = try handle.read(upToCount: min(65536, cap + 1 - data.count)), !chunk.isEmpty
                        {
                            data.append(chunk)
                        }
                        try handle.close()
                        let truncated = data.count > cap
                        if truncated {
                            data.removeLast()
                            if process.isRunning { process.terminate() }
                        }
                        exit.wait()
                        if cancelled.withLock({ $0 }) { throw CancellationError() }
                        let noMatches =
                            allowNoMatches && process.terminationReason == .exit && process.terminationStatus == 1
                        if !truncated && !noMatches && process.terminationStatus != 0 {
                            if let diagnostics { throw ReaderError.network(diagnostics.failure()) }
                            throw ReaderError(
                                "Git could not read this revision or path. Refresh the repository and check the selection."
                            )
                        }
                        continuation.resume(returning: Output(data: data, truncated: truncated))
                    } catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
            if process.isRunning { process.terminate() }
        }
        try Task.checkCancellation()
        return output
    }
}

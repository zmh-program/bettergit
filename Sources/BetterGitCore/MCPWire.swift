import Darwin
import Foundation

package struct MCPTool: Sendable {
    package let name: String
    package let description: String
    package let inputSchema: Data

    package init(name: String, description: String, inputSchema: Data) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
    }
}

package enum MCPWire {
    typealias Call = @Sendable (String, Data) async throws -> String

    package static func serve(
        tools: [MCPTool], call: @escaping @Sendable (String, Data) async throws -> String
    ) async throws {
        try await serve(input: .standardInput, output: .standardOutput, tools: tools, call: call)
    }

    static func serve(input: FileHandle, output: FileHandle, tools: [MCPTool], call: @escaping Call) async throws {
        let connection = try Connection(output: output, tools: tools, call: call)
        var line = Data()
        var overflow = false
        while let data = try await read(input) {
            try Task.checkCancellation()
            var chunk = data[...]
            while !chunk.isEmpty {
                let end = chunk.firstIndex(of: 10) ?? chunk.endIndex
                if line.count + end - chunk.startIndex > 1_048_576 { overflow = true }
                if !overflow { line.append(chunk[..<end]) }
                guard end < chunk.endIndex else { break }
                if overflow || !line.isEmpty { try await connection.receive(overflow ? nil : line) }
                overflow = false
                line.removeAll(keepingCapacity: true)
                chunk = chunk[(end + 1)...]
            }
        }
        if overflow || !line.isEmpty { try await connection.receive(nil) }
        try await connection.finish()
    }

    // An idle stdin must not block Swift's cooperative executor or the active review.
    private static func read(_ input: FileHandle) async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                // FileHandle.read(upToCount:) on macOS can wait for a full buffer, deadlocking a client
                // that waits for initialize to complete before it writes anything else.
                var buffer = Data(count: 65_536)
                var count: Int
                repeat {
                    count = buffer.withUnsafeMutableBytes {
                        Darwin.read(input.fileDescriptor, $0.baseAddress, $0.count)
                    }
                } while count < 0 && errno == EINTR
                if count < 0 {
                    continuation.resume(throwing: POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO))
                } else {
                    continuation.resume(returning: count == 0 ? nil : buffer.prefix(count))
                }
            }
        }
    }

    private enum ID: Hashable {
        case integer(Int)
        case string(String)

        init?(_ raw: Any?) {
            if let value = raw as? String {
                self = .string(value)
            } else if let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), let value = Int(exactly: n) {
                self = .integer(value)
            } else {
                return nil
            }
        }

        var value: Any {
            switch self {
            case .integer(let id): id
            case .string(let id): id
            }
        }
    }

    private actor Connection {
        typealias Object = [String: Any]
        static let modern = "2026-07-28"
        static let legacy = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
        let output: FileHandle
        let tools: [Object]
        let call: Call
        let server = ["name": "bettergit", "version": "1.0.0"]
        let capabilities: Object = ["tools": Object()]
        var initialized = false
        var pending: [ID: Task<Void, Error>] = [:]
        var tail: Task<Void, Error>?

        init(output: FileHandle, tools: [MCPTool], call: @escaping Call) throws {
            self.output = output
            self.call = call
            self.tools = try tools.map { tool in
                guard let schema = try JSONSerialization.jsonObject(with: tool.inputSchema) as? Object,
                    schema["type"] as? String == "object"
                else { throw ReaderError("Invalid review tool schema.") }
                return ["name": tool.name, "description": tool.description, "inputSchema": schema]
            }
        }

        func finish() async throws {
            try await tail?.value
        }

        func receive(_ line: Data?) throws {
            guard let line, let raw = try? JSONSerialization.jsonObject(with: line, options: .fragmentsAllowed)
            else { return try error(nil, -32700, "Invalid JSON or frame size.") }
            guard let request = raw as? Object, request["jsonrpc"] as? String == "2.0",
                let method = request["method"] as? String, request["result"] == nil, request["error"] == nil
            else { return try error(nil, -32600, "Invalid request.") }
            let params = request["params"] as? Object
            guard request["id"] != nil else {
                if method == "notifications/cancelled", let target = ID(params?["requestId"]) {
                    pending[target]?.cancel()
                }
                return
            }
            guard let id = ID(request["id"]), pending[id] == nil else {
                return try error(nil, -32600, "Invalid or duplicate request ID.")
            }
            guard request["params"] == nil || params != nil else {
                return try error(id, -32602, "Parameters must be an object.")
            }
            if method == "initialize" {
                guard !initialized, let version = params?["protocolVersion"] as? String else {
                    return try error(id, -32602, "Expected one initialization with a protocol version.")
                }
                initialized = true
                return try reply(
                    id, modern: false,
                    [
                        "protocolVersion": Self.legacy.contains(version) ? version : Self.legacy[0],
                        "capabilities": capabilities, "serverInfo": server,
                    ])
            }

            // Modern stdio clients use per-request metadata, with no initialize handshake.
            let meta = params?["_meta"] as? Object
            let version = meta?["io.modelcontextprotocol/protocolVersion"] as? String
            let modern = version != nil
            if let version {
                guard version == Self.modern else {
                    return try error(
                        id, -32022, "Unsupported protocol version",
                        data: [
                            "supported": [Self.modern] + Self.legacy, "requested": version,
                        ])
                }
                guard meta?["io.modelcontextprotocol/clientCapabilities"] is Object else {
                    return try error(id, -32602, "Missing client capabilities.")
                }
            } else if !initialized && method != "ping" {
                return try error(id, -32600, "Initialize the server first.")
            }

            switch method {
            case "ping":
                try reply(id, modern: modern, [:])
            case "server/discover" where modern:
                try reply(
                    id, modern: true,
                    [
                        "supportedVersions": [Self.modern] + Self.legacy, "capabilities": capabilities,
                        "_meta": ["io.modelcontextprotocol/serverInfo": server], "cacheScope": "private", "ttlMs": 0,
                    ])
            case "tools/list":
                var result: Object = ["tools": tools]
                if modern {
                    result["cacheScope"] = "private"
                    result["ttlMs"] = 0
                }
                try reply(id, modern: modern, result)
            case "tools/call":
                guard let name = params?["name"] as? String, tools.contains(where: { $0["name"] as? String == name }),
                    let arguments = (params?["arguments"] ?? Object()) as? Object
                else { return try error(id, -32602, "Unknown tool or invalid arguments.") }
                guard pending.count < 16 else { return try error(id, -32603, "Too many pending tools.") }
                let data = try JSONSerialization.data(withJSONObject: arguments)
                enqueue(id, modern: modern, name: name, data: data)
            default:
                try error(id, -32601, "Method not found.")
            }
        }

        // Serialize edits to the same review while still accepting pings and cancellation.
        private func enqueue(_ id: ID, modern: Bool, name: String, data: Data) {
            let task = Task { [previous = tail] in
                defer { pending[id] = nil }
                try await previous?.value
                guard !Task.isCancelled else { return }
                var failed = false
                let text: String
                do {
                    text = try await call(name, data)
                } catch {
                    failed = true
                    text = (error as? ReaderError)?.localizedDescription ?? "The review tool could not finish."
                }
                guard !Task.isCancelled else { return }
                try reply(id, modern: modern, ["content": [["type": "text", "text": text]], "isError": failed])
            }
            pending[id] = task
            tail = task
        }

        private func reply(_ id: ID, modern: Bool, _ result: Object) throws {
            var payload = result
            if modern { payload["resultType"] = "complete" }
            try write(["jsonrpc": "2.0", "id": id.value, "result": payload])
        }

        private func error(_ id: ID?, _ code: Int, _ message: String, data: Object? = nil) throws {
            var payload: Object = ["code": code, "message": message]
            payload["data"] = data
            try write(["jsonrpc": "2.0", "id": id?.value ?? NSNull(), "error": payload])
        }

        private func write(_ object: Object) throws {
            var bytes = try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
            bytes.append(10)
            try output.write(contentsOf: bytes)
        }
    }
}

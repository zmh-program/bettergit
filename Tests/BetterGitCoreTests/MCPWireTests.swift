import Foundation
import Testing

@testable import BetterGitCore

private let demoTool = MCPTool(
    name: "read_diff", description: "Read changed lines.",
    inputSchema: Data(#"{"type":"object","properties":{"path":{"type":"string"}}}"#.utf8))

private let hello = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#
private let ready = #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#
private let meta =
    #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","#
    + #""io.modelcontextprotocol/clientCapabilities":{}}"#
private typealias Message = [String: Any]

private func exchange(
    _ messages: [String],
    call: @escaping @Sendable (String, Data) async throws -> String = { _, _ in
        Issue.record("Unexpected tool invocation")
        return ""
    }
) async throws -> [Message] {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    try Data((messages.joined(separator: "\n") + "\n").utf8).write(to: file)
    let source = try FileHandle(forReadingFrom: file)
    defer { try? source.close() }
    let pipe = Pipe()
    try await MCPWire.serve(input: source, output: pipe.fileHandleForWriting, tools: [demoTool], call: call)
    try pipe.fileHandleForWriting.close()
    let bytes = try #require(try pipe.fileHandleForReading.readToEnd())
    #expect(bytes.last == 10)
    return try bytes.split(separator: 10).map { line in
        let item = try #require(try JSONSerialization.jsonObject(with: line) as? Message)
        #expect(item["jsonrpc"] as? String == "2.0")
        return item
    }
}

@Test func mcpWireInitializesListsAndInvokesTools() async throws {
    let results = try await exchange([
        hello, ready,
        #"{"jsonrpc":"2.0","id":0,"method":"ping"}"#,
        #"{"jsonrpc":"2.0","id":"list","method":"tools/list"}"#,
        #"{"jsonrpc":"2.0","id":"call","method":"tools/call","params":{"name":"read_diff","arguments":{"path":"A.swift"}}}"#,
    ]) { name, args in
        #expect(name == "read_diff")
        let arguments = try JSONDecoder().decode([String: String].self, from: args)
        #expect(arguments == ["path": "A.swift"])
        return "first\n第二行"
    }
    try #require(results.count == 4)
    let info = try #require(results[0]["result"] as? Message)
    #expect(info["protocolVersion"] as? String == "2025-06-18")
    #expect((info["capabilities"] as? Message)?["tools"] is Message)
    #expect(results[1]["id"] as? Int == 0)
    #expect((results[1]["result"] as? Message)?.count == 0)
    let tools = try #require((results[2]["result"] as? Message)?["tools"] as? [Message])
    #expect((tools.first?["inputSchema"] as? Message)?["type"] as? String == "object")
    let result = try #require(results[3]["result"] as? Message)
    #expect(results[3]["id"] as? String == "call")
    #expect(result["isError"] as? Bool == false)
    #expect((result["content"] as? [Message])?.first?["text"] as? String == "first\n第二行")
}

@Test func mcpWireNegotiatesModernAndLegacyVersions() async throws {
    let replies = try await exchange([
        #"{"jsonrpc":"2.0","id":1,"method":"server/discover","params":{\#(meta)}}"#,
        #"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{\#(meta)}}"#,
        #"{"jsonrpc":"2.0","id":3,"method":"ping","params":{\#(meta)}}"#.replacingOccurrences(
            of: "2026-07-28", with: "2099-01-01"),
    ])
    try #require(replies.count == 3)
    let discovery = try #require(replies[0]["result"] as? Message)
    #expect((discovery["supportedVersions"] as? [String])?.contains("2026-07-28") == true)
    #expect((replies[1]["result"] as? Message)?["resultType"] as? String == "complete")
    #expect((replies[2]["error"] as? Message)?["code"] as? Int == -32022)
    let legacy = try await exchange([hello.replacingOccurrences(of: "2025-06-18", with: "unknown")])
    #expect((legacy.first?["result"] as? Message)?["protocolVersion"] as? String == "2025-11-25")
}

@Test func mcpWireFailsClosedAndResynchronizesAfterOversizedInput() async throws {
    let replies = try await exchange([
        #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"read_diff"}}"#,
        hello, ready, "bad json", String(repeating: "x", count: 1_200_000),
        #"{"jsonrpc":"2.0","method":"tools/call","params":{"name":"read_diff"}}"#,
        #"{"jsonrpc":"2.0","id":true,"method":"tools/call","params":{"name":"read_diff"}}"#,
        #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"unknown"}}"#,
        #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"read_diff","arguments":false}}"#,
        #"{"jsonrpc":"2.0","id":4,"method":"missing"}"#,
        #"{"jsonrpc":"2.0","id":5,"method":"ping"}"#,
    ])
    try #require(replies.count == 9)
    #expect(replies[0]["error"] != nil)
    let codes = replies.dropFirst(2).compactMap { ($0["error"] as? Message)?["code"] as? Int }
    #expect(codes == [-32700, -32700, -32600, -32602, -32602, -32601])
    #expect(replies.last?["id"] as? Int == 5)
}

@Test func mcpWireSeparatesToolFailuresFromProtocolErrors() async throws {
    let replies = try await exchange([
        hello, ready,
        #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"read_diff"}}"#,
        #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"read_diff","arguments":{"path":"B"}}}"#,
    ]) { _, data in
        if try JSONDecoder().decode([String: String].self, from: data).isEmpty {
            throw ReaderError("Select a file.")
        }
        throw NSError(domain: "private-error-details", code: -1)
    }
    try #require(replies.count == 3)
    for item in replies.dropFirst() {
        let result = try #require(item["result"] as? Message)
        #expect(result["isError"] as? Bool == true)
        let message = try #require((result["content"] as? [Message])?.first?["text"] as? String)
        #expect(!message.contains("private-error-details"))
        if item["id"] as? Int == 2 { #expect(message == "Select a file.") }
    }
}

@Test func mcpWireProcessesCancellationWithoutWaitingForEOF() async throws {
    let input = Pipe()
    let output = Pipe()
    let writer = input.fileHandleForWriting
    let request = #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"read_diff"}}"#
    try writer.write(contentsOf: Data(([hello, ready, request].joined(separator: "\n") + "\n").utf8))
    let safeguard = Task {
        try await Task.sleep(for: .seconds(3))
        try? writer.close()
    }
    defer { safeguard.cancel() }
    try await MCPWire.serve(input: input.fileHandleForReading, output: output.fileHandleForWriting, tools: [demoTool]) {
        _, _ in
        let stop = #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":2}}"#
        let ping = #"{"jsonrpc":"2.0","id":3,"method":"ping"}"#
        try writer.write(contentsOf: Data("\(stop)\n\(ping)\n".utf8))
        try writer.close()
        try await Task.sleep(for: .seconds(2))
        Issue.record("Cancelled tool did not stop")
        return "discard"
    }
    try output.fileHandleForWriting.close()
    let bytes = try #require(try output.fileHandleForReading.readToEnd())
    let ids = try bytes.split(separator: 10).map { line in
        try #require((try JSONSerialization.jsonObject(with: line) as? Message)?["id"] as? Int)
    }
    #expect(ids == [1, 3])
}

import Testing

@testable import BetterGitApp

@Test func tokenRangesStayOnTheirOwnLine() throws {
    let language = try #require(Language.detect("example.swift"))
    var lexer = Lexer(language)
    var state = [Lexer.Frame]()
    let first = lexer.scan("if", &state)
    let saved = Array(lexer.spans[first])
    let second = lexer.scan("  if", &state)
    #expect(Array(lexer.spans[first]) == saved)
    #expect(Array(lexer.spans[second]) == [Span(start: 2, end: 4, token: .keyword)])
}

@Test func highlightingHandlesUnicodeAndLongLines() throws {
    let language = try #require(Language.detect("example.tsx"))
    var lexer = Lexer(language)
    var state = [Lexer.Frame]()
    for line in [
        "const symbol = '🌱';", "/* comment", "end */ return <div>{symbol}</div>", String(repeating: "x", count: 50000),
    ] {
        let range = lexer.scan(line, &state)
        #expect(lexer.spans[range].allSatisfy { $0.start >= 0 && $0.end <= line.utf16.count && $0.start < $0.end })
    }
}

import Foundation
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

private func rewrite(_ before: String, _ after: String, _ ext: String = "ts") -> Diff {
    let old = before.components(separatedBy: "\n").map { "-" + $0 }
    let new = after.components(separatedBy: "\n").map { "+" + $0 }
    let patch = "@@ -1,\(old.count) +1,\(new.count) @@\n" + (old + new).joined(separator: "\n")
    return Diff(patch: patch, path: "source." + ext)
}

private func automatic(_ diff: Diff) -> [Int] {
    diff.groups.filter(\.isAutomatic).flatMap { $0.ranges.flatMap { $0 } }.sorted()
}

@Test func importsRetainEveryBindingAndTheOrderOfEvaluation() {
    let old = "import { useRef, type Change as Patch, edit } from 'editor';"
    let new = "import {\n  type Change as Patch,\n  edit,\n  useRef,\n} from \"editor\";"
    let diff = rewrite(old, new)
    #expect(diff.groups.map(\.kind) == [.imports])
    #expect(automatic(diff) == Array(diff.lines.indices))
    #expect(diff.source(.left) == old)
    #expect(diff.source(.right) == new)
    for variant in [
        new.replacingOccurrences(of: "type ", with: ""),
        new.replacingOccurrences(of: "Patch", with: "Edit"),
        new.replacingOccurrences(of: "editor", with: "viewer"),
        new.replacingOccurrences(of: "edit,", with: "edit, edit,"),
    ] {
        #expect(automatic(rewrite(old, variant)).isEmpty)
    }
    let first = "import a from 'one';"
    for other in ["import b from 'two';", "import 'register';", "import {} from 'register';", "require('register');"] {
        #expect(automatic(rewrite(first + "\n" + other, other + "\n" + first)).isEmpty)
    }
    #expect(automatic(rewrite("import 'startup';", "import 'shutdown';")).isEmpty)
}

@Test func fileImportsRespectSyntaxAndSideEffects() {
    let block = "import A from 'a';\nimport B from 'b';\nimport C from 'c';"
    let diff = Diff(file: block + "\nimport 'side-effect';\n" + block, path: "file.tsx")
    #expect(automatic(diff) == [0, 1, 2, 4, 5, 6])
    #expect(Diff(file: "/*\n" + block + "\n*/", path: "file.js").groups.isEmpty)
    #expect(Diff(file: "`\n" + block + "\n`", path: "file.ts").groups.isEmpty)
    #expect(Diff(file: block, path: "file.md").groups.isEmpty)
    let imports = "import Foundation\nimport AppKit\nimport SwiftUI"
    #expect(automatic(Diff(file: imports, path: "file.swift")) == [0, 1, 2])
    #expect(automatic(Diff(file: imports, path: "file.swift", isTruncated: true)).isEmpty)
    let added = Diff(
        patch: "@@ -0,0 +1,3 @@\n+" + imports.replacingOccurrences(of: "\n", with: "\n+"), path: "file.swift")
    #expect(added.groups.first?.isAutomatic == false)
}

@Test func conservativeSpelling() {
    let cases: [(String, String, String)] = [
        ("py", "    send()", "        send()"), ("yaml", "  enabled: true", "    enabled: true"),
        ("sh", "foo=bar", "foo = bar"), ("css", "section.warn", "section .warn"),
        ("ts", "return value", "return\nvalue"), ("ts", "async () => x", "async\n() => x"),
        ("ts", "return /a  b/g", "return /a b/g"), ("js", "x + +y", "x++y"),
        ("ts", "const s = 'a  b'", "const s = 'a b'"), ("ts", "a /* b  c */", "a /* b c */"),
        ("ts", "let x = 1 // a b", "let x = 1 // ab"), ("ts", "foo bar", "foobar"),
        ("ts", "const s = `a\nb c\n`", "const s = `a\nb  c\n`"),
        ("tsx", "<p>hello world</p>", "<p>hello   world</p>"),
        ("ts", "const é = 1", "const e\u{301} = 1"), ("ts", "x = 1.0", "x = 1 .0"),
        ("swift", "x + y", "x +y"), ("swift", "try? run()", "try ? run()"),
        ("swift", "let text = \"\"\"\n hello\n \"\"\"", "let text = \"\"\"\n  hello\n \"\"\""),
        ("go", "return result", "return\nresult"), ("go", "value := `a b`", "value := `a  b`"),
        ("java", "a - -b", "a--b"), ("kt", "x?.let()", "x ? .let()"),
        ("json", #"{"name":"a  b"}"#, #"{"name":"a b"}"#),
    ]
    for (ext, old, new) in cases {
        #expect(automatic(rewrite(old, new, ext)).isEmpty, "\(ext) \(old)")
    }
}

@Test func wrapsOnlyAtContinuations() {
    for (ext, old, new) in [
        ("ts", "run(1, value, user);", "run(\n  1,\n  value,\n  user\n);"),
        ("json", #"{"name":1,"age":2}"#, "{\n  \"name\": 1,\n  \"age\": 2\n}"),
        ("swift", "let x=1", "    let x = 1"), ("java", "int n=1;", "int n = 1;"),
        ("kt", "val i=1", "val i = 1"), ("go", "var i=1", "var i = 1"),
    ] {
        let diff = rewrite(old, new, ext)
        #expect(automatic(diff) == Array(diff.lines.indices), "\(ext) \(old)")
    }
}

@Test func realChangeAmidFormattingAndInsertions() throws {
    let before = (1...24).map { "const v\($0)=\($0);" }
    var after = (1...24).map { "  const v\($0) = \($0);" }
    after[12] = "  const v13 = 99;"
    after.insert("  audit();", at: 6)
    let diff = rewrite(before.joined(separator: "\n"), after.joined(separator: "\n"))
    let hidden = automatic(diff)
    #expect(diff.lines.indices.filter { !hidden.contains($0) } == [12, 30, 37])
    let pairs = diff.pairs(in: try #require(diff.edits.first))
    #expect(pairs.compactMap(\.0) == Array(0..<24))
    #expect(pairs.compactMap(\.1) == Array(24..<49))
    #expect(pairs.contains { $0.0 == 12 && $0.1 == 37 })
    #expect(pairs.contains { $0.0 == nil && $0.1 == 30 })
    #expect(diff.lines[37].marks.contains { $0.contains(14) })
}

@Test func blankRunsAndMovesAreDifferent() {
    let blank = Diff(patch: "@@ -1 +1,4 @@\n x\n+\n+  \n+\t\n", path: "app.ts")
    #expect(blank.groups.map(\.kind) == [.blankLines])
    let moved = Diff(
        patch:
            "@@ -1,4 +1,4 @@\n-function result() {\n-  return bar();\n-}\n x\n+function result() {\n+  return bar();\n+}\n",
        path: "app.ts")
    #expect(moved.groups.map(\.kind) == [.relocation])
    #expect(moved.groups.first?.ranges == [0..<3, 4..<7])
    #expect(automatic(moved).isEmpty)
}

@Test func unknownContextAndBudgetsFallBack() {
    let body = "\n-let a=1;\n+let a = 1;\n"
    let patch = "@@ -1 +1 @@" + body
    #expect(Diff(patch: patch, path: "a.ts", isTruncated: true).groups.isEmpty)
    #expect(Diff(patch: "@@ -28 +28 @@" + body, path: "a.ts").groups.isEmpty)
    #expect(Diff(patch: patch + "\\ No newline at end of file", path: "a.ts").groups.isEmpty)
    #expect(Diff(patch: "@@ -1,2 +1,2 @@" + body, path: "a.ts").groups.isEmpty)
    let huge = Diff(patch: "@@ -1 +1,16001 @@" + body + String(repeating: "+line\n", count: 16000), path: "a.ts")
    #expect(huge.lines.count == 16_002)
    #expect(huge.groups.isEmpty)
}

@Test func aLargeRewriteSpendsEmphasisOnTheRemainingEdit() {
    let old = (0..<2500).map { "const value\($0)=\($0);" }
    var new = (0..<2500).map { "const value\($0) = \($0);" }
    new[1600] = "const value1600 = 9999;"
    let diff = rewrite(old.joined(separator: "\n"), new.joined(separator: "\n"))
    #expect(automatic(diff).count == 4998)
    #expect(diff.lines[1600].marks.contains { $0.contains(17) })
    #expect(diff.lines[4100].marks.contains { $0.contains(19) })
}

@Test func noGuessingOnEvaluationOrUnsupportedSyntax() {
    for (ext, old, new) in [
        ("ts", "import 'register';", "import   'register';"),
        ("ts", "import {} from 'register';", "import { } from 'register';"),
        ("js", "require('register')", "require( 'register' )"),
        ("swift", "let value = #\"\"\"\na b\n\"\"\"#", "let value = #\"\"\"\na  b\n\"\"\"#"),
        ("ts", "a();\nb();\na();", " b();\n a();\n a();"),
    ] {
        #expect(automatic(rewrite(old, new, ext)).isEmpty, "\(ext) \(old)")
    }
}

@Test func indentationUnderNewControlFlowNeedsReview() {
    let before = "save();\npublish();\nnotify();"
    let after = "if (approved) {\n  save();\n  publish();\n}\n notify();"
    let diff = rewrite(before, after)
    #expect(automatic(diff) == [2, 7])
    #expect(automatic(rewrite("save();", "if (approved)\n  save();")).isEmpty)
    let literal = rewrite("log(\"{\");\nsave();", "log(\"}\");\n  save();")
    #expect(automatic(literal) == [1, 3])
}

@Test func inlineMarksDistinguishIdentifiersAndLeaveUnchangedOperatorsAlone() {
    let rename = rewrite("return Az + 1;", "return BY + 1;")
    #expect(automatic(rename).isEmpty)
    #expect(rename.lines.map(\.marks) == [[7..<9], [7..<9]])
    let assignment = rewrite("const n=10;", "const n = 50;")
    #expect(assignment.lines[0].marks == [8..<10])
    #expect(assignment.lines[1].marks == [7..<8, 9..<12])
}

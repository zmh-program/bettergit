import AppKit
import Foundation
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

private let guide = """
    ---
    title: Guide
    ---

    # Install `bettergit`

    <!-- hidden
    note -->
    Read **code** from [the guide](docs/guide.md).
    Second line.

    - one
    - [x] two
      - nested

    3. third

    > Quoted

    ```swift
    let a = 1

    let b = 2
    ```

    | Name | Size |
    |:-----|-----:|
    | a    | 1    |
    | b    |      |

    ---

    Last.
    """

private func describe(_ manuscript: Manuscript) -> [String] {
    manuscript.entries.map { entry in
        let old = entry.old.map { manuscript.old[$0].plain }
        let new = entry.new.map { manuscript.new[$0].plain }
        return switch entry.kind {
        case .same: "  \(new ?? "")"
        case .added: "+ \(new ?? "")"
        case .removed: "- \(old ?? "")"
        case .changed:
            "~ "
                + entry.pieces.map { piece in
                    let source = piece.kind == .removed ? old ?? "" : new ?? ""
                    let text = (source as NSString).substring(
                        with: NSRange(location: piece.range.lowerBound, length: piece.range.count))
                    return switch piece.kind {
                    case .same: text
                    case .removed: "[-\(text)-]"
                    case .added, .changed: "{+\(text)+}"
                    }
                }.joined()
        }
    }
}

private func compare(_ old: String, _ new: String) -> Manuscript {
    Manuscript(old: Writing.markdown(old), new: Writing.markdown(new))
}

@Test func markdownKeepsItsStructureAndTheLinesItCameFrom() throws {
    let leaves = Writing.markdown(guide)
    #expect(
        leaves.map(\.plain) == [
            "title: Guide", "Install bettergit", "Read code from the guide. Second line.", "one", "two", "nested",
            "third", "Quoted", "let a = 1", "", "let b = 2", "Name\tSize", "a\t1", "b\t", "", "Last.",
        ])
    #expect(
        leaves.map(\.kind) == [
            .code, .heading(1), .text, .text, .text, .text, .text, .text, .code, .code, .code, .row, .row, .row, .rule,
            .text,
        ])
    #expect(leaves.map(\.marker) == ["", "", "", "•", "☑", "•", "3.", "", "", "", "", "", "", "", "", ""])
    #expect(leaves.map(\.depth) == [0, 0, 0, 1, 1, 2, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    let lines = leaves.map { $0.lines?.lowerBound }
    #expect(lines == [2, 5, 9, 12, 13, 14, 16, 18, 21, 22, 23, 26, 28, 29, nil, 33])
    #expect(leaves[2].lines == 9...10)
    #expect(leaves[7].quotes.count == 1)
    #expect(Set(leaves[8...10].map(\.group)).count == 1 && leaves[8].group != leaves[0].group)
    #expect(leaves[2].text.attribute(.link, at: 16, effectiveRange: nil) as? URL == URL(string: "docs/guide.md"))
}

@Test func proseComparesWordsInsideAParagraph() {
    #expect(
        describe(
            compare(
                "# Setup\n\nRun the installer and wait ten minutes for it to finish.\n\nDone.",
                "# Setup\n\nRun the installer and wait two minutes for it to finish.\n\nNow restart.\n\nDone."))
            == [
                "  Setup", "~ Run the installer and wait [-ten-]{+two+} minutes for it to finish.", "+ Now restart.",
                "  Done.",
            ])
    #expect(
        describe(compare("Cats sleep all day long.", "Quarterly revenue grew beyond expectations."))
            == ["- Cats sleep all day long.", "+ Quarterly revenue grew beyond expectations."])
}

@Test func proseWithoutSpacesIsComparedWordByWord() {
    let read = "\u{8BFB}\u{53D6}"
    let remote = "\u{8FDC}\u{7A0B}"
    let local = "\u{672C}\u{5730}"
    let repository = "\u{4ED3}\u{5E93}\u{3002}"
    let script = compare(read + remote + repository, read + local + repository)
    #expect(describe(script) == ["~ \(read)[-\(remote)-]{+\(local)+}\(repository)"])
    #expect(script.words(0) == "\(read)\(remote) \(local)\(repository)")
}

@Test func whatWentAndWhatCameStandApart() {
    let script = compare(
        "Read from the server on launch.\n\nWait for it to finish the work.",
        "Read from the local journal on launch.\n\nWait for it to finish the work now.")
    #expect(script.words(0) == "Read from the server local journal on launch.")
    #expect(script.words(1) == "Wait for it to finish the work now.")
}

@Test func numbersAndCompoundWordsChangeAsAWhole() {
    #expect(
        describe(compare("Swift 6.0 ships at 11:00 on 2026-11-02.", "Swift 6.2 ships at 10:30 on 2026-12-20."))
            == ["~ Swift [-6.0-]{+6.2+} ships at [-11:00-]{+10:30+} on [-2026-11-02-]{+2026-12-20+}."])
    #expect(
        describe(compare("You can't open the old-style file here.", "You don't open the new-style file here."))
            == ["~ You [-can't-]{+don't+} open the [-old-style-]{+new-style+} file here."])
    #expect(
        describe(compare("Keep an offline copy of it.", "Keep an offline-first copy of it."))
            == ["~ Keep an offline{+-first+} copy of it."])
    let code = compare("```\nserver.port = 1\n```", "```\nserver.host = 1\n```")
    #expect(code.entries.map(\.marks) == [[7..<11], [7..<11]])
}

@Test func cellsNextToEachOtherAreComparedOnTheirOwn() {
    let head = "| Event | Trigger | Often |\n| --- | --- | --- |\n"
    #expect(
        describe(compare(head + "| Refresh | Manual | Once |", head + "| Refresh | Background | Hourly |")).last
            == "~ Refresh\t[-Manual-]{+Background+}\t[-Once-]{+Hourly+}")
    #expect(
        describe(compare(head + "| Refresh | here | there |", head + "| Refresh | there | here |")).last
            == "~ Refresh\t[-here-]{+there+}\t[-there-]{+here+}")
}

@Test func renumberingAListIsNotAChangeButTickingATaskIs() {
    #expect(
        describe(compare("1. first\n2. second", "1. zero\n2. first\n3. second"))
            == ["+ zero", "  first", "  second"])
    let task = compare("- [ ] ship it", "- [x] ship it")
    #expect(task.entries.map(\.kind) == [.changed] && describe(task) == ["~ ship it"])
}

@Test func formattingAndLinkChangesAreSeen() {
    #expect(compare("A plain word.", "A **plain** word.").entries.map(\.kind) == [.changed])
    #expect(compare("See [it](a.md).", "See [it](b.md).").entries.map(\.kind) == [.changed])
    #expect(compare("## Title", "### Title").entries.map(\.kind) == [.changed])
}

@Test func codeAndTablesAreComparedLineByLine() {
    #expect(
        describe(
            compare(
                "```js\nstart()\nlet port = 3000\nlet host = 1\nstop()\n```",
                "```js\nstart()\nlet port = 8080\nlet host = 2\nstop()\n```"))
            == [
                "  start()", "- let port = 3000", "- let host = 1", "+ let port = 8080", "+ let host = 2", "  stop()",
            ])
    let table = compare("|A|B|\n|-|-|\n|x|1|\n|y|2|", "|A|B|\n|-|-|\n|x|1|\n|y|3|\n|z|4|")
    #expect(describe(table) == ["  A\tB", "  x\t1", "~ y\t[-2-]{+3+}", "+ z\t4"])
}

@Test func codeStaysWholeWhenWhatFollowsItGoesAway() {
    let script = compare(
        "```\nfirst\nbuild\n```\n\n> Words that go away.\n\nEnd.", "```\nfirst\nbuild --fast\n./run\n```\n\nEnd.")
    #expect(
        script.entries.indices.map { "\(script.entries[$0].kind) \(script.leaf($0)?.plain ?? "")" } == [
            "same first", "removed build", "added build --fast", "added ./run", "removed Words that go away.",
            "same End.",
        ])
}

@Test func aDocumentThatIsNewIsReadWithoutMarks() {
    let added = Manuscript(old: nil, new: Writing.markdown("# New\n\nText"))
    #expect(!added.isCompared && added.entries.map(\.kind) == [.same, .same])
    let removed = Manuscript(old: Writing.markdown("# Old"), new: nil)
    #expect(!removed.isCompared && removed.entries.map(\.old) == [0])
    #expect(added.stretches(revealed: []) == [.shown(0..<2)])
}

@Test func unchangedProseFoldsAndSaysWhereItGoesOn() {
    let body = (0..<40).map { "Paragraph number \($0)." }
    var fresh = body
    fresh[30] = "Paragraph number thirty."
    let old =
        "# Top\n\n" + body[..<20].joined(separator: "\n\n") + "\n\n## Later\n\n" + body[20...].joined(separator: "\n\n")
    let new =
        "# Top\n\n" + fresh[..<20].joined(separator: "\n\n") + "\n\n## Later\n\n"
        + fresh[20...].joined(separator: "\n\n")
    let manuscript = compare(old, new)
    #expect(manuscript.stretches(revealed: []) == [.gap(0..<30), .shown(30..<35), .gap(35..<42)])
    #expect(manuscript.scope(of: 30) == "Later")
    #expect(
        manuscript.stretches(revealed: IndexSet(integersIn: 0..<30)) == [.shown(0..<35), .gap(35..<42)])
}

@Test func sourceLinesLeadToTheProseMadeFromThem() {
    let manuscript = compare(
        "# Title\n\nOld words stay here.\n\nEnd.", "# Title\n\nIntro.\n\nNew words stay here.\n\nEnd.")
    #expect(manuscript.entry(at: 5, .right) == manuscript.entry(at: 3, .left))
    #expect(manuscript.entry(at: 7, .right) == manuscript.entries.count - 1)
    #expect(manuscript.entry(at: 6, .right) == manuscript.entry(at: 5, .right))
    #expect(manuscript.entry(at: 99, .right) == manuscript.entries.count - 1)
}

@Test func richTextIsReadAtOneSizeAndCompared() throws {
    func rtf(_ words: String, bold: String) throws -> Data {
        let text = NSMutableAttributedString(
            string: "Report\n", attributes: [.font: NSFont.systemFont(ofSize: 22), .foregroundColor: NSColor.black])
        text.append(
            NSAttributedString(
                string: words + "\n",
                attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.black]))
        text.append(
            NSAttributedString(
                string: bold, attributes: [.font: NSFont.boldSystemFont(ofSize: 11), .foregroundColor: NSColor.red]))
        return try text.data(
            from: NSRange(location: 0, length: text.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
    }
    let old = try Writing.rich(try rtf("The budget is ten thousand.", bold: "Final"))
    let new = try Writing.rich(try rtf("The budget is twelve thousand.", bold: "Final"))
    #expect(new.map(\.plain) == ["Report", "The budget is twelve thousand.", "Final"])
    let body = try #require(new[1].text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
    let title = try #require(new[0].text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
    #expect(body.pointSize == Writing.size && title.pointSize == Writing.size * 2)
    let final = try #require(new[2].text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
    #expect(final.fontDescriptor.symbolicTraits.contains(.bold))
    #expect(
        describe(Manuscript(old: old, new: new))
            == ["  Report", "~ The budget is [-ten-]{+twelve+} thousand.", "  Final"])
    #expect(throws: (any Error).self) { try Writing.rich(Data("broken".utf8)) }
}

@Test func largeRewrittenProseIsComparedInTime() {
    let old = (0..<3000).map { "Old paragraph \($0) with some words." }.joined(separator: "\n\n")
    let new = (0..<3000).map { "Fresh text \($0 * 7) that shares little." }.joined(separator: "\n\n")
    let start = ContinuousClock.now
    let manuscript = compare(old, new)
    #expect(manuscript.entries.count == 6000)
    #expect(start.duration(to: .now) < .seconds(8))
}

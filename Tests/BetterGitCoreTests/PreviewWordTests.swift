import AppKit
import Testing

@testable import BetterGitCore

private func wordFixture(_ type: NSAttributedString.DocumentType) throws -> Data {
    let content = NSMutableAttributedString(string: "Briefing\nOwner\tStatus\nRenée\tReady\n")
    content.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 20), range: NSRange(location: 0, length: 8))
    content.addAttribute(.link, value: "https://example.invalid/", range: NSRange(location: 9, length: 5))
    return try content.data(
        from: NSRange(location: 0, length: content.length), documentAttributes: [.documentType: type])
}

@Test func wordPreviewReadsOfficeDocumentsOffline() async throws {
    let cases: [(String, NSAttributedString.DocumentType)] = [
        ("notes.DOCX", .officeOpenXML), ("draft.doc", .docFormat), ("plan.odt", .openDocument), ("file.rtf", .rtf),
    ]
    for (path, type) in cases {
        let original = try wordFixture(type)
        let (rtf, text) = try await PreviewWord.render(original, path: path)
        #expect(text.hasPrefix("Briefing\nOwner"))
        #expect(text.contains("Renée") && text.contains("Ready"))
        let parsed = try #require(NSAttributedString(rtf: rtf, documentAttributes: nil))
        #expect(parsed.string == text)
        #expect(parsed.attribute(.link, at: 9, effectiveRange: nil) == nil)
        let font = try #require(parsed.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        #expect(font.pointSize == 20)
        #expect(font.fontDescriptor.symbolicTraits.contains(.bold))
    }
}

@Test func wordPreviewRejectsMalformedAndMislabeledDocuments() async throws {
    let original = try wordFixture(.officeOpenXML)
    for (file, data) in [
        ("fake.doc", Data("<html><img src='file:///tmp/hidden'></html>".utf8)), ("wrong.odt", original),
        ("test.docx", Data(original.prefix(200))), ("notes.rtf", Data()), ("document.docm", original),
        ("empty.rtf", Data(#"{\rtf1\ansi}"#.utf8)),
    ] {
        await #expect(throws: ReaderError.self) { try await PreviewWord.render(data, path: file) }
    }
}

@Test func wordPreviewStopsWhenCancelled() async throws {
    let original = try wordFixture(.rtf)
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await PreviewWord.render(original, path: "cancel.rtf")
    }
    await #expect(throws: CancellationError.self) { try await task.value }
}

@Test func wordPreviewBlocksActiveAndOversizedPackages() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let original = folder.appendingPathComponent("source.docx")
    try wordFixture(.officeOpenXML).write(to: original)
    for name in ["vbaProject.bin", "custom.xml", "large.dat"] {
        let file = folder.appendingPathComponent(name)
        if name == "large.dat" {
            try Data().write(to: file)
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: 24 * 1024 * 1024)
            try handle.close()
        } else {
            try Data((name == "custom.xml" ? #"<!ENTITY test "text">"# : "sample").utf8).write(to: file)
        }
        let archive = try await Command.run(
            "/usr/bin/bsdtar",
            ["--format", "zip", "-cf", "-", "@" + original.path, "-C", folder.path, name], cap: 512 * 1024)
        #expect(!archive.truncated)
        let error = await #expect(throws: ReaderError.self) {
            try await PreviewWord.render(archive.data, path: "sample.docx")
        }
        if name == "large.dat" { #expect(error?.localizedDescription.contains("preview limit") == true) }
    }
}

@Test func wordPreviewRecoversBuiltInHeadingsAndLists() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let namespace = "http://schemas.openxmlformats.org"
    let entries = [
        ("Title", "Plan"), ("Normal", "Body"), ("Heading1", "Section"), ("Heading2", "Task"),
        ("ListBullet", "First"), ("ListBullet", "• Already marked"), ("ListNumber", "One"),
        ("ListNumber", "Two"), ("Normal", "Two"),
    ]
    let paragraphs = entries.map { style, text in
        """
        <w:p><w:pPr><w:pStyle w:val="\(style)"/></w:pPr><w:r><w:t>\(text)</w:t></w:r></w:p>
        """
    }.joined()
    let parts = [
        "[Content_Types].xml": """
        <Types xmlns="\(namespace)/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Override PartName="/word/document.xml"
        ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
        </Types>
        """,
        "_rels/.rels": """
        <Relationships xmlns="\(namespace)/package/2006/relationships">
        <Relationship Id="rId1" Target="word/document.xml"
        Type="\(namespace)/officeDocument/2006/relationships/officeDocument"/>
        </Relationships>
        """,
        "word/document.xml": """
        <w:document xmlns:w="\(namespace)/wordprocessingml/2006/main">
        <w:body>\(paragraphs)
        <w:p><w:pPr><w:numPr><w:numId w:val="8"/></w:numPr></w:pPr><w:r><w:t>Four</w:t></w:r></w:p>
        </w:body></w:document>
        """,
        "word/numbering.xml": """
        <w:numbering xmlns:w="\(namespace)/wordprocessingml/2006/main">
        <w:abstractNum w:abstractNumId="2"><w:lvl w:ilvl="0"><w:numFmt w:val="decimal"/></w:lvl></w:abstractNum>
        <w:num w:numId="8"><w:abstractNumId w:val="2"/>
        <w:lvlOverride w:ilvl="0"><w:startOverride w:val="4"/></w:lvlOverride></w:num></w:numbering>
        """,
    ]
    for (path, xml) in parts {
        let file = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(xml.utf8).write(to: file)
    }
    let file = try await Command.run(
        "/usr/bin/bsdtar", ["--format", "zip", "-cf", "-", "-C", folder.path] + parts.keys.sorted(), cap: 128 * 1024)
    let (data, text) = try await PreviewWord.render(file.data, path: "review.docx")
    let value = try #require(NSAttributedString(rtf: data, documentAttributes: nil))
    #expect(value.string == text)
    #expect(text.contains("• First\n• Already marked\n1. One\n2. Two\nTwo\n4. Four"))
    let sizes = try ["Plan", "Section", "Task", "Body"].map { title in
        let index = (text as NSString).range(of: title).location
        try #require(index != NSNotFound)
        let font = try #require(value.attribute(.font, at: index, effectiveRange: nil) as? NSFont)
        if title != "Body" { #expect(font.fontDescriptor.symbolicTraits.contains(.bold)) }
        return font.pointSize
    }
    #expect(sizes[0] > sizes[1] && sizes[1] > sizes[2] && sizes[2] > sizes[3])
}

@Test func wordPreviewAvoidsApplyingStylesToUnmatchedParagraphs() throws {
    let document = """
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
        <w:body><w:p><w:pPr><w:pStyle w:val="ListBullet"/></w:pPr><w:r><w:t>Original</w:t></w:r></w:p>
        </w:body></w:document>
        """
    let structure = PreviewWordStructure(document: Data(document.utf8), numbering: nil)
    for text in ["Other\n", "Original\nExtra\n", "• Original\n"] {
        let value = NSMutableAttributedString(string: text)
        try structure.restore(in: value)
        #expect(value.string == text)
    }
}

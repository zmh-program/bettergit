import AppKit
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

private let paths = ["src/rates.ts", "src/checkout.ts", "package.json", "src/rates.spec.ts"]

private let guide = Insight(
    summary: "The rate moves to the server.",
    notes: [
        .init(path: "src/checkout.ts", tier: 2, comment: "Uses the new rate."),
        .init(path: "src/rates.ts", tier: 1, comment: "Changes the rate."),
        .init(path: "package.json", tier: 3, comment: "Routine metadata."),
        .init(path: "gone.ts", tier: 1, comment: "Not part of the change."),
        .init(path: "src/rates.spec.ts", tier: 7, comment: "A tier nobody defined."),
    ], sampledFiles: 3, totalFiles: 4, partial: true)

// What was asked of dsh, and how many of the questions were given up.
private actor Desk {
    private(set) var asked: [String] = []
    private(set) var dropped = 0
    private var isOpen = false

    func note(_ request: InsightRequest, _ again: Bool) {
        asked.append("\(request.action.rawValue) \(request.language.rawValue)\(again ? " again" : "")")
    }
    func drop() { dropped += 1 }
    func open() { isOpen = true }
    func wait() async throws {
        while !isOpen { try await Task.sleep(for: .milliseconds(5)) }
    }
}

@MainActor private func until(_ isReached: @MainActor () async -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while !(await isReached()), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
    try #require(await isReached())
}

private func source(_ desk: Desk, isHeld: Bool = false) -> Fixture {
    var backend = Fixture(compare: { _ in .fixture(paths.map { .fixture($0) }) })
    backend.answer = { request, again in
        await desk.note(request, again)
        do {
            if isHeld { try await desk.wait() }
        } catch {
            await desk.drop()
            throw error
        }
        return guide
    }
    return backend
}

// Nothing is sent anywhere to show what was answered before: only what this Mac kept is read.
@Test @MainActor func savedGuideIsShownWithoutAsking() async throws {
    let desk = Desk()
    var backend = source(desk)
    backend.remembered = { $0.action == .review && $0.language == .simplifiedChinese ? guide : nil }
    let insights = Insights(backend: backend)
    let page = try await Page.open(.pull(1), backend: backend)
    let question = try #require(page.guide(in: .simplifiedChinese))
    #expect(insights.answer(to: question.topic) == nil && !insights.isUnasked(question.topic))
    for _ in 0..<5 { insights.recall(question) }
    #expect(!insights.isUnasked(question.topic))
    try await reach { insights.answer(to: question.topic) == guide }
    #expect(!insights.isRunning(question.topic) && !insights.isUnasked(question.topic))

    // Each language has its own answer.
    let english = try #require(page.guide(in: .english))
    #expect(english.topic != question.topic)
    insights.recall(english)
    try await until { insights.isUnasked(english.topic) }
    #expect(insights.answer(to: english.topic) == nil && !insights.isRunning(english.topic))
    #expect(await desk.asked.isEmpty)
}

@Test(arguments: [0, 10]) @MainActor func guideIsAskedForOnceAndArrives(delay: Int) async throws {
    let desk = Desk()
    var backend = source(desk)
    backend.answer = { request, again in
        await desk.note(request, again)
        try await Task.sleep(for: .milliseconds(delay))
        return guide
    }
    let insights = Insights(backend: backend)
    let page = try await Page.open(.pull(1), backend: backend)
    let question = try #require(page.guide(in: .simplifiedChinese))
    insights.ask(question)
    #expect(insights.isRunning(question.topic))
    insights.ask(question)
    try await reach { insights.answer(to: question.topic) == guide }
    #expect(!insights.isRunning(question.topic) && insights.failure(of: question.topic) == nil)
    #expect(await desk.asked == ["review Simplified Chinese"])
}

@Test @MainActor func slowGuideRunsWhileTheReaderGoesOnAndCanBeStopped() async throws {
    let desk = Desk()
    let backend = source(desk, isHeld: true)
    let insights = Insights(backend: backend)
    let first = try #require(try await Page.open(.pull(1), backend: backend).guide(in: .simplifiedChinese))
    let second = try #require(try await Page.open(.pull(2), backend: backend).guide(in: .simplifiedChinese))
    #expect(first.topic != second.topic)

    // The reader asks about one change and goes on to ask about another: both are worked on.
    insights.ask(first)
    insights.ask(second)
    let since = try #require(insights.since(first.topic))
    #expect(since <= .now && insights.isRunning(second.topic) && !insights.isUnasked(first.topic))
    try await until { await desk.asked.count == 2 }

    insights.stop(first.topic)
    #expect(!insights.isRunning(first.topic) && insights.isRunning(second.topic))
    #expect(insights.isUnasked(first.topic) && !insights.isUnasked(second.topic))
    try await until { await desk.dropped == 1 }
    await desk.open()
    try await reach { insights.answer(to: second.topic) == guide }
    // What was stopped does not turn up after all.
    try await Task.sleep(for: .milliseconds(30))
    #expect(insights.answer(to: first.topic) == nil && insights.failure(of: first.topic) == nil)
}

@Test @MainActor func earlierAnswerStaysWhileItIsAskedAgainAndWhenThatFails() async throws {
    let desk = Desk()
    var backend = source(desk)
    let fresh = Insight(summary: "Read again.")
    backend.answer = { request, again in
        await desk.note(request, again)
        if again {
            try await desk.wait()
            return fresh
        }
        if request.action == .explain { throw ReaderError("dsh is unavailable.") }
        return guide
    }
    let insights = Insights(backend: backend)
    let page = try await Page.open(.pull(1), backend: backend)
    let question = try #require(page.guide(in: .simplifiedChinese))
    insights.ask(question)
    try await reach { insights.answer(to: question.topic) == guide }

    insights.ask(question, again: true)
    #expect(insights.isRunning(question.topic) && insights.answer(to: question.topic) == guide)
    await desk.open()
    try await reach { insights.answer(to: question.topic) == fresh }
    #expect(await desk.asked == ["review Simplified Chinese", "review Simplified Chinese again"])

    let failing = try #require(page.explanation(of: "src/rates.ts", in: .english))
    insights.ask(failing)
    try await reach { insights.failure(of: failing.topic) == "dsh is unavailable." }
    #expect(!insights.isRunning(failing.topic) && insights.answer(to: failing.topic) == nil)
    // Asking again clears what went wrong while it runs.
    insights.ask(failing)
    #expect(insights.failure(of: failing.topic) == nil)
}

// Only what the question needs leaves the reader, and nothing where there is nothing committed to read.
@Test @MainActor func questionsCarryOnlyWhatTheyNeed() async throws {
    let backend = source(Desk())
    let repo = Repository.fixture("one")
    let page = try await Page.open(.pull(1), backend: backend)
    let review = try #require(page.guide(in: .japanese)).request
    #expect(review.action == .review && review.language == .japanese && review.repository == repo.path)
    #expect(review.pull?.number == 1 && review.title == "Pull 1" && review.changes?.head == "head")
    #expect(review.path == nil && review.text == nil)

    let file = try #require(page.explanation(of: "src/rates.ts", in: .english)).request
    #expect(file.action == .explain && file.path == "src/rates.ts" && file.changes?.head == "head")
    #expect(file.text == nil && file.pull?.number == 1)
    let piece = try #require(page.explanation(of: "src/rates.ts", text: "export const discount = 0.15", in: .english))
    #expect(piece.request.text == "export const discount = 0.15" && piece.request.path == "src/rates.ts")
    #expect(piece.request.changes == nil && piece.topic != page.explanation(of: "src/rates.ts", in: .english)?.topic)
    #expect(page.explanation(of: "src/rates.ts", text: " \n", in: .english) == nil)

    let words = try #require(Question.translation(of: "Please check the rate.", into: .simplifiedChinese, in: repo))
    #expect(words.request.action == .translate && words.request.text == "Please check the rate.")
    #expect(words.request.pull == nil && words.request.changes == nil && words.request.path == nil)
    #expect(words.request.title.isEmpty && words.request.repository == repo.path)
    // Without a language to translate into, and without words, there is nothing to ask.
    #expect(Question.translation(of: "Please check the rate.", into: .original, in: repo) == nil)
    #expect(Question.translation(of: "  ", into: .english, in: repo) == nil)

    // Work that is not committed is not sent as a change, and a lone file is not a change at all.
    let tree = Worktree(path: "/fixture/one", branch: "topic", sha: "abc")
    let working = try await Page.open(Subject(repo: repo, kind: .worktree(tree, base: nil)), backend: backend)
    #expect(working.guide(in: .english) == nil && working.explanation(of: "src/rates.ts", in: .english) == nil)
    #expect(working.explanation(of: "src/rates.ts", text: "let a = 1", in: .english)?.request.changes == nil)
    let compared = try await Page.open(Subject(repo: repo, kind: .worktree(tree, base: "main")), backend: backend)
    #expect(compared.guide(in: .english) != nil)
    let lone = try await Page.open(Subject(repo: repo, kind: .file("example.swift", ref: "HEAD")), backend: backend)
    #expect(lone.guide(in: .english) == nil)
}

@Test @MainActor func languageIsChosenOnceAndKept() async throws {
    try await withStore { store in
        let preferences = Preferences(store: store)
        #expect(preferences.language == .simplifiedChinese)
        preferences.language = .japanese
        #expect(Preferences(store: store).language == .japanese)
        preferences.language = .original
        #expect(Preferences(store: store).language == .original)
    }
}

@Test func languagesAreNamedTheWayTheirOwnReadersWriteThem() {
    let titles = InsightLanguage.allCases.map(\.title)
    #expect(Set(titles).count == InsightLanguage.allCases.count && !titles.contains(""))
    #expect(InsightLanguage.original.title == "Original" && InsightLanguage.english.title == "English")
    #expect(InsightLanguage.german.title == "Deutsch")
    let chinese = Locale(identifier: "zh-Hans").localizedString(forIdentifier: "zh-Hans")
    #expect(InsightLanguage.simplifiedChinese.title == chinese)
    #expect(InsightLanguage.simplifiedChinese.title != InsightLanguage.simplifiedChinese.rawValue)
    #expect(InsightLanguage.traditionalChinese.title != InsightLanguage.simplifiedChinese.title)
    for language in [InsightLanguage.spanish, .french, .portuguese] {
        #expect(language.title.first?.isUppercase == true && language.title != language.rawValue)
    }
}

// The guide says what to read first, and every file it names says so where it is read and where it is listed.
@Test @MainActor func guideRanksTheFilesOfTheChangeWhereTheyAreRead() async throws {
    try await withStore { store in
        let backend = source(Desk())
        let book = try await book([.pull(1)], backend)
        let page = try #require(book.chapters.first)
        let sections = Guide.sections(of: guide, in: page)
        #expect(sections.map(\.tier) == [.focus, .normal, .routine])
        #expect(sections.map { $0.notes.map(\.path) } == [["src/rates.ts"], ["src/checkout.ts"], ["package.json"]])
        #expect(Set(Tier.allCases.map { ReaderMark.bell($0).color }).count == 3)

        let insights = Insights(backend: backend)
        let question = try #require(page.guide(in: .english))
        #expect(insights.notes(in: book, language: .english).isEmpty)
        insights.ask(question)
        try await reach { insights.answer(to: question.topic) != nil }
        let notes = insights.notes(in: book, language: .english)
        #expect(notes.count == 3 && notes["\(page.subject.id)\nsrc/rates.ts"]?.tier == 1)
        #expect(insights.notes(in: book, language: .japanese).isEmpty)

        let rows = Outline.rows(
            of: book, sieve: Sieve(), excluded: [], filter: "", notes: notes, viewed: Viewed(store: store))
        let focus = try #require(rows.first { $0.title.text == "rates.ts" })
        #expect(focus.trailing.first?.mark == .bell(.focus))
        #expect(focus.help.hasSuffix("Changes the rate."))
        let routine = try #require(rows.first { $0.title.text == "package.json" })
        #expect(routine.trailing.contains { $0.mark == .bell(.routine) })
        let plain = try #require(rows.first { $0.title.text == "checkout.ts" })
        #expect(
            plain.trailing.first?.mark == .bell(.normal)
        )
        #expect(plain.icon?.mark == .change(.modified))

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 700, height: 600))
        let canvas = Canvas(frame: scroll.bounds)
        scroll.documentView = canvas
        canvas.fit(700)
        canvas.present(book)
        try await reach { canvas.blocks.contains(where: \.isFile) && canvas.blocks.allSatisfy { !$0.isPending } }
        canvas.apply(Style(size: 14, isSplit: false), sieve: Sieve(), notes: notes)
        canvas.relayout(keeping: .init())
        canvas.arrange()
        let labels = canvas.subviews.compactMap { ($0 as? FileHeader)?.accessibilityLabel() }
        #expect(labels.contains { $0.hasPrefix("src/rates.ts, Focus, ") })
        #expect(labels.contains { $0.hasPrefix("package.json, Routine, ") })
        #expect(labels.contains { $0.hasPrefix("src/checkout.ts, Normal, ") })
        canvas.present(nil)
        withExtendedLifetime(scroll) {}
    }
}

@Test @MainActor func translationTakesThePlaceOfTheWordsUntilTheReaderGoesBack() async throws {
    let desk = Desk()
    var backend = source(desk)
    backend.answer = { request, again in
        await desk.note(request, again)
        return Insight(summary: "Translated words")
    }
    let insights = Insights(backend: backend)
    let repo = Repository.fixture("one")
    let words = try #require(Question.translation(of: "Please check the rate.", into: .simplifiedChinese, in: repo))
    #expect(insights.shown(words) == nil)
    insights.toggle(words)
    #expect(insights.isRunning(words.topic) && insights.shown(words) == nil)
    try await reach { insights.shown(words) == "Translated words" }

    // Going back to the original and to the translation again asks nothing more.
    insights.toggle(words)
    #expect(insights.shown(words) == nil && !insights.isRunning(words.topic))
    insights.toggle(words)
    #expect(insights.shown(words) == "Translated words")
    #expect(await desk.asked == ["translate Simplified Chinese"])

    // What was translated before stands in again without being asked for.
    var keeping = source(desk)
    keeping.remembered = { $0.action == .translate ? Insight(summary: "Kept words") : nil }
    let kept = Insights(backend: keeping)
    kept.recall(words)
    try await reach { kept.shown(words) == "Kept words" }
    #expect(await desk.asked.count == 1)
}

@Test @MainActor func keyAsksForTheGuideOnceAndStopsItWhileItRuns() async throws {
    try await withStore { store in
        let desk = Desk()
        let browser = browser(source(desk, isHeld: true), store)
        browser.jump(to: .pull(1))
        try await reach { browser.chapter?.set != nil }
        let insights = browser.library.insights
        let topic = try #require(browser.guide?.topic)
        browser.askGuide()
        #expect(insights.isRunning(topic))
        browser.askGuide()
        #expect(!insights.isRunning(topic))
        browser.askGuide()
        await desk.open()
        try await reach { insights.answer(to: topic) != nil }

        // With the guide there, the key asks nothing more. Asking again is said in so many words.
        browser.askGuide()
        #expect(!insights.isRunning(topic))
        #expect(await desk.asked == ["review Simplified Chinese", "review Simplified Chinese"])
        browser.askGuide(again: true)
        try await until { await desk.asked.last == "review Simplified Chinese again" }

        // Another language is another question.
        browser.preferences.language = .english
        let other = try #require(browser.guide?.topic)
        #expect(other != topic && insights.answer(to: other) == nil)
    }
}

@Test @MainActor func selectedCodeOrTheFileUnderTheEyeIsWhatGetsExplained() async throws {
    let book = try await book([.pull(1)], source(Desk()))
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 700, height: 600))
    let canvas = Canvas(frame: scroll.bounds)
    scroll.documentView = canvas
    canvas.fit(700)
    canvas.present(book)
    try await reach { canvas.blocks.contains(where: \.isFile) && canvas.blocks.allSatisfy { !$0.isPending } }
    canvas.relayout(keeping: .init())
    var asked: [String] = []
    var places: [NSRect] = []
    canvas.onExplain = {
        asked.append("\($0.title): \($0.text ?? "the file")")
        places.append($0.place)
    }

    let first = try #require(canvas.blocks.first { $0.isFile })
    canvas.explain()
    #expect(asked == ["\(first.path): the file"])

    let block = try #require(canvas.blocks.first { $0.path == "src/rates.ts" })
    let diff = try #require(block.diff)
    let line = try #require(diff.lines.firstIndex { $0.text.hasPrefix("new ") })
    let caret = Selection.Caret(line: line, offset: 0)..<Selection.Caret(line: line, offset: 3)
    canvas.selection = Selection(block: block.id, side: nil, anchor: caret, head: caret)
    canvas.explain()
    #expect(asked.last == "src/rates.ts:\(diff.lines[line].new): new")
    let chosen = try #require(places.last)
    #expect(canvas.visibleRect.contains(chosen) && chosen.height >= canvas.metrics.lineHeight)

    let whole = Selection.Caret(line: 0, offset: 0)..<Selection.Caret(line: diff.lines.count - 1, offset: 3)
    canvas.selection = Selection(block: block.id, side: nil, anchor: whole, head: whole)
    canvas.explain()
    let all = try #require(places.last)
    #expect(all.minY < chosen.maxY && all.maxY >= chosen.maxY && all.height > chosen.height)

    canvas.explain(block)
    #expect(asked.last == "src/rates.ts: the file")
    canvas.present(nil)
    withExtendedLifetime(scroll) {}
}

@Test @MainActor func sourceLocationsResolveOnlyAtTheExactRevisionAndSide() throws {
    let diff = Diff(
        patch: """
            @@ -48,4 +48,4 @@
             begin()
            -delay(5)
            +delay(0)
             save()
             end()
            """, path: "app.swift")
    func mark(_ side: Side, _ quote: String, end: Int = 49) -> ReviewSegment {
        ReviewSegment(
            side: side, line: 49, endLine: end, start: 6, end: end == 49 ? 7 : 6, quote: quote,
            explanation: "Check the order of completions.")
    }
    let before = try #require(diff.location(of: mark(.left, "5")))
    let after = try #require(diff.location(of: mark(.right, "0")))
    #expect(before.first == 1 && after.first == 2)
    #expect(after.ranges[2] == 6..<7)
    #expect(diff.location(of: mark(.left, "0")) == nil)
    let span = try #require(diff.location(of: mark(.right, "0)\nsave()", end: 50)))
    #expect(span.ranges == [2: 6..<8, 3: 0..<6])
    #expect(diff.location(of: mark(.right, "0)\nskip()", end: 50)) == nil)
}

@Test @MainActor func guideIncludesDescriptionWithoutASecondRequest() async throws {
    let desk = Desk()
    var backend = source(desk)
    backend.answer = { request, again in
        await desk.note(request, again)
        return Insight(summary: "Review the rate.", translation: "Translated description")
    }
    let insights = Insights(backend: backend)
    let page = try await Page.open(.pull(1), backend: backend)
    let request = try #require(page.guide(in: .simplifiedChinese))
    var prose = try #require(
        Question.translation(of: "Source description", into: .simplifiedChinese, in: page.subject.repo))
    prose.guide = request.topic
    insights.ask(request)
    try await reach { insights.answer(to: request.topic) != nil }
    #expect(insights.shown(prose) == "Translated description")
    insights.toggle(prose)
    #expect(insights.shown(prose) == nil)
    insights.toggle(prose)
    #expect(insights.shown(prose) == "Translated description")
    #expect(await desk.asked.count == 1)
}

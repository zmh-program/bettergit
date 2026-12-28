import AppKit
import BetterGitCore
import SwiftUI

extension Browser {
    var chapter: Page? { book.flatMap { $0.chapters[safe: $0.chapter] } }

    var guide: Question? { chapter?.guide(in: preferences.language) }

    // Stops a guide that is under way. A guide that is there is asked for again only when that is said.
    func askGuide(again: Bool = false) {
        guard let guide else { return }
        let insights = library.insights
        if insights.isRunning(guide.topic) {
            insights.stop(guide.topic)
        } else if again || insights.answer(to: guide.topic) == nil {
            insights.ask(guide, again: again)
        }
    }

    var prose: Question? {
        chapter?.descriptionQuestion(in: preferences.language)
    }
}

extension Subject {
    var prose: String {
        switch kind {
        case .pull(let pr, .all): pr.body
        case .pull(_, .commit(let commit)), .commit(let commit): commit.body
        default: ""
        }
    }
}

// Marks what Agent wrote, so that it is never taken for what the change itself says.
private struct Spark: View {
    var body: some View {
        Image(systemName: "sparkles").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.muted)
            .accessibilityHidden(true)
    }
}

private struct Working: View {
    let text: String
    let since: Date
    let stop: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).foregroundStyle(Color.ink)
            TimelineView(.periodic(from: since, by: 1)) { moment in
                Text("\(max(0, Int(moment.date.timeIntervalSince(since))))s").monospacedDigit()
                    .foregroundStyle(Color.muted)
            }
            Button("Stop", action: stop).buttonStyle(.quiet)
        }
        .font(.system(size: 13))
        .accessibilityElement(children: .combine)
    }
}

// Offers the guide and the translation of what the change says about itself, once it is known what was saved.
struct Asks: View {
    @Environment(Preferences.self) private var preferences: Preferences?
    @Environment(Library.self) private var library: Library?
    let subject: Subject
    let page: Page?

    var body: some View {
        if let insights = library?.insights, let language = preferences?.language {
            row(insights, language)
        }
    }

    @ViewBuilder private func row(_ insights: Insights, _ language: InsightLanguage) -> some View {
        let prose =
            page?.descriptionQuestion(in: language)
            ?? Question.translation(of: subject.prose, into: language, in: subject.repo)
        let guide = page?.guide(in: language).flatMap { insights.isUnasked($0.topic) ? $0 : nil }
        if prose != nil || guide != nil {
            Flow(spacing: 18) {
                if let prose { TranslationControl(question: prose, insights: insights) }
                if let guide {
                    Button {
                        insights.ask(guide)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "sparkles").font(.system(size: 11.5, weight: .medium))
                            Text("Guide me through this change")
                        }
                    }
                    .buttonStyle(.quiet)
                    .help("Ask Agent what this change does and which files to read first")
                }
            }
        }
    }
}

struct GuideCard: View {
    @Environment(Browser.self) private var browser: Browser?
    @Environment(Preferences.self) private var preferences: Preferences?
    @Environment(Library.self) private var library: Library?
    let page: Page

    var body: some View {
        if let insights = library?.insights, let language = preferences?.language,
            let question = page.guide(in: language)
        {
            let _ = insights.recall(question)
            let answer = insights.answer(to: question.topic)
            let since = insights.since(question.topic)
            let failure = insights.failure(of: question.topic)
            if answer != nil || since != nil || failure != nil {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 6) {
                        Spark()
                        Text("Guide").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.ink)
                        Text(language.title).font(.system(size: 13)).foregroundStyle(Color.muted)
                        if let answer, answer.partial {
                            Text(
                                answer.sampledFiles < answer.totalFiles
                                    ? "·  \(answer.sampledFiles) of \(answer.totalFiles) files"
                                    : "·  Excerpts"
                            )
                            .font(.system(size: 12.5)).foregroundStyle(Color.muted)
                        }
                        Spacer(minLength: 8)
                        if answer != nil, since == nil {
                            Button("Ask Again") { insights.ask(question, again: true) }.buttonStyle(.quiet)
                        }
                    }
                    if let since {
                        Working(
                            text: answer == nil ? "Agent is reading this change" : "Agent is reading it again",
                            since: since
                        ) { insights.stop(question.topic) }
                    }
                    if let failure {
                        Notice(text: failure, action: ("Try Again", { insights.ask(question, again: answer != nil) }))
                    }
                    if let answer { content(answer) }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.raised, in: .rect(cornerRadius: 10, style: .continuous))
                .padding(.top, 4)
            }
        }
    }

    @ViewBuilder private func content(_ answer: Insight) -> some View {
        if !answer.summary.isEmpty {
            MarkdownView(answer.summary).foregroundStyle(Color.ink).textSelection(.enabled)
        }
        let notes = Guide.notes(of: answer, in: page)
        let links = notes.filter { !$0.segments.isEmpty }
        if !links.isEmpty {
            Flow(spacing: 14, lineSpacing: 8) {
                ForEach(links, id: \.path) { note in
                    let id = "\(page.subject.id)\n\(note.path)"
                    ForEach(note.segments, id: \.self) { mark in
                        Button {
                            browser?.canvas?.follow(mark, in: id)
                        } label: {
                            HStack(spacing: 5) {
                                AttentionBell(tier: Tier(note))
                                Text((note.path as NSString).lastPathComponent)
                                    .lineLimit(1).truncationMode(.middle)
                                Text(mark.reference).monospacedDigit().foregroundStyle(Color.muted)
                                Image(systemName: "arrow.down.right").font(.system(size: 10))
                            }
                            .font(.system(size: 13, weight: .medium)).contentShape(.rect)
                        }
                        .buttonStyle(.plain).help("Go to \(note.path) · \(mark.reference)")
                    }
                }
            }
        }
    }
}

struct Translated<Content: View>: View {
    @Environment(Preferences.self) private var preferences: Preferences?
    @Environment(Library.self) private var library: Library?
    let source: String
    let repo: Repository
    @ViewBuilder let content: (String) -> Content

    var body: some View {
        let question = preferences.flatMap { Question.translation(of: source, into: $0.language, in: repo) }
        let insights = library?.insights
        let _ = question.map { insights?.recall($0) }
        let translation = question.flatMap { insights?.shown($0) }
        VStack(alignment: .leading, spacing: 8) {
            content(source)
            if let translation, translation != source {
                content(translation)
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) { Rectangle().fill(Color.hairline).frame(width: 2) }
            }
            if let question, let insights { TranslationControl(question: question, insights: insights) }
        }
    }
}

private struct TranslationControl: View {
    let question: Question
    let insights: Insights

    var body: some View {
        let topic = question.topic
        let language = question.topic.language.title
        if let since = insights.since(topic) {
            Working(text: "Translating", since: since) { insights.stop(topic) }
        } else if let failure = insights.failure(of: topic) {
            Notice(text: failure, action: ("Try Again", { insights.ask(question) }))
        } else if insights.shown(question) != nil {
            HStack(spacing: 6) {
                Spark()
                Text("Translated into \(language)").foregroundStyle(Color.muted)
                Button("Hide translation") { insights.toggle(question) }.buttonStyle(.quiet)
            }
            .font(.system(size: 12.5))
        } else {
            Button("Translate") { insights.toggle(question) }.buttonStyle(.quiet)
                .help("Ask Agent to translate this into \(language)")
        }
    }
}

extension InsightLanguage {
    private var code: String? {
        switch self {
        case .original: nil
        case .simplifiedChinese: "zh-Hans"
        case .traditionalChinese: "zh-Hant"
        case .english: "en"
        case .japanese: "ja"
        case .korean: "ko"
        case .spanish: "es"
        case .french: "fr"
        case .german: "de"
        case .portuguese: "pt"
        }
    }

    // Each language is named the way its own readers write it, as the system spells it.
    private static let titles = Dictionary(
        uniqueKeysWithValues: allCases.map { language -> (InsightLanguage, String) in
            guard let code = language.code else { return (language, "Original") }
            let locale = Locale(identifier: code)
            let name = locale.localizedString(forIdentifier: code) ?? language.rawValue
            return (language, name.prefix(1).capitalized(with: locale) + name.dropFirst())
        })

    var title: String { Self.titles[self] ?? rawValue }
}

struct InsightMenu: View {
    @Environment(Browser.self) private var browser
    @Environment(Preferences.self) private var preferences
    @Environment(Library.self) private var library
    @State private var isHovered = false

    var body: some View {
        let isRunning = browser.guide.map { library.insights.isRunning($0.topic) } ?? false
        Menu {
            InsightItems(browser: browser, preferences: preferences, hasShortcuts: false)
        } label: {
            ZStack {
                if isRunning {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "sparkles").font(.system(size: 14, weight: .medium))
                        .foregroundStyle(isHovered ? Color.ink : Color.muted)
                }
            }
            .frame(width: 30, height: 28)
            .background(Color.primary.opacity(isHovered ? 0.05 : 0), in: .rect(cornerRadius: 7, style: .continuous))
            .contentShape(.rect)
            .animation(Motion.fade, value: isHovered)
        }
        .onHover { isHovered = $0 }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Ask Agent about what you are reading")
        .accessibilityLabel("Ask Agent")
    }
}

struct InsightItems: View {
    let browser: Browser?
    let preferences: Preferences
    var hasShortcuts = true

    var body: some View {
        let insights = browser?.library.insights
        let guide = browser?.guide
        let isRunning = guide.map { insights?.isRunning($0.topic) == true } ?? false
        let hasAnswer = guide.map { insights?.answer(to: $0.topic) != nil } ?? false
        Button(isRunning ? "Stop Guide" : hasAnswer ? "Ask for the Guide Again" : "Guide Me Through This Change") {
            browser?.askGuide(again: hasAnswer)
        }
        .keyboardShortcut(hasShortcuts ? KeyboardShortcut("g", modifiers: [.option, .command]) : nil)
        .disabled(guide == nil)
        Button("Explain Selection or File") { browser?.canvas?.explain() }
            .keyboardShortcut(hasShortcuts ? KeyboardShortcut("e", modifiers: [.option, .command]) : nil)
            .disabled(browser?.book == nil || browser?.mode != .changes)
        let prose = browser?.prose
        let isShown = prose.map { insights?.shown($0) != nil } ?? false
        Button(isShown ? "Hide Description Translation" : "Translate Description") {
            prose.map { insights?.toggle($0) }
        }
        .keyboardShortcut(hasShortcuts ? KeyboardShortcut("t", modifiers: [.option, .command]) : nil)
        .disabled(prose == nil)
        Divider()
        Picker("Language", selection: Bindable(preferences).language) {
            ForEach(InsightLanguage.allCases, id: \.self) { Text($0.title).tag($0) }
        }
    }
}

struct ExplanationView: View {
    @Environment(Library.self) private var library
    let question: Question
    let title: String
    let close: () -> Void
    let settle: (Bool) -> Void

    var body: some View {
        let insights = library.insights
        let topic = question.topic
        let answer = insights.answer(to: topic)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Spark()
                Text("Explain").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.ink)
                Text(title).font(.system(size: 13)).foregroundStyle(Color.muted).lineLimit(1).truncationMode(.head)
                Spacer(minLength: 8)
                if let answer, !insights.isRunning(topic) {
                    Button("Copy") { NSPasteboard.general.copy(answer.summary) }.buttonStyle(.quiet)
                    Button("Ask Again") { insights.ask(question, again: true) }.buttonStyle(.quiet)
                }
            }
            if let since = insights.since(topic) {
                Working(text: "Asking Agent", since: since) { answer == nil ? close() : insights.stop(topic) }
            }
            if let failure = insights.failure(of: topic) {
                Notice(text: failure, action: ("Try Again", { insights.ask(question, again: answer != nil) }))
            }
            if let answer {
                let words = MarkdownView(answer.summary).foregroundStyle(Color.ink).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ViewThatFits(in: .vertical) {
                    words
                    ScrollView { words }
                }
                .frame(maxHeight: 380)
                if answer.partial {
                    Text("Agent could not read all of it.").font(.system(size: 12.5)).foregroundStyle(Color.muted)
                }
            }
        }
        .padding(16)
        .frame(width: 480, alignment: .leading)
        .onChange(of: insights.isRunning(topic)) { _, isRunning in settle(isRunning) }
        .onExitCommand(perform: close)
    }
}

// Closing the explanation gives up a question that is still being answered, so while it is being answered a
// click elsewhere does not close it.
@MainActor final class Explanation: NSObject, NSPopoverDelegate {
    private(set) static var current: Explanation?
    let popover = NSPopover()
    private let question: Question
    private let insights: Insights
    private weak var book: Book?

    static func present(_ question: Question, title: String, at rect: NSRect, of view: NSView, browser: Browser) {
        current?.popover.close()
        let explanation = Explanation(question, browser.library.insights)
        explanation.book = browser.book
        let host = NSHostingController(
            rootView: ExplanationView(
                question: question, title: title, close: { [weak explanation] in explanation?.popover.close() },
                settle: { [weak explanation] in explanation?.settle(isRunning: $0) }
            )
            .environment(browser).environment(browser.preferences).environment(browser.library))
        host.sizingOptions = .preferredContentSize
        explanation.popover.contentViewController = host
        explanation.popover.delegate = explanation
        current = explanation
        if browser.library.insights.answer(to: question.topic) == nil { browser.library.insights.ask(question) }
        explanation.settle(isRunning: browser.library.insights.isRunning(question.topic))
        explanation.popover.show(relativeTo: rect, of: view, preferredEdge: .maxY)
    }

    private func settle(isRunning: Bool) { popover.behavior = isRunning ? .applicationDefined : .semitransient }

    static func keep(for book: Book?) {
        guard let current, current.book !== book else { return }
        Task { current.popover.close() }
    }

    private init(_ question: Question, _ insights: Insights) {
        self.question = question
        self.insights = insights
    }

    func popoverDidClose(_ notification: Notification) {
        insights.stop(question.topic)
        if Self.current === self { Self.current = nil }
    }
}

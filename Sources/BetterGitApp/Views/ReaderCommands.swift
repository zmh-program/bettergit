import AppKit
import BetterGitCore
import SwiftUI

struct ReaderCommands: Commands {
    @FocusedValue(Browser.self) private var browser
    let preferences: Preferences

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Divider()
            Button("Go to…") { browser?.showsPalette.toggle() }.keyboardShortcut("k").disabled(browser == nil)
            Button("Choose Projects…") { browser?.showsProjects = true }
                .keyboardShortcut("p", modifiers: [.command, .shift]).disabled(browser == nil)
        }
        CommandGroup(after: .pasteboard) {
            Button("Copy with Location") { browser?.canvas?.copyQuote(nil) }
                .keyboardShortcut("c", modifiers: [.option, .command]).disabled(browser?.book == nil)
            Button("Copy Location") { browser?.canvas?.copyLocation(nil) }
                .keyboardShortcut("c", modifiers: [.control, .command]).disabled(browser?.book == nil)
        }
        CommandGroup(replacing: .textEditing) {
            Button("Find in Changes") { browser?.beginSearch() }.keyboardShortcut("f").disabled(browser?.book == nil)
            Group {
                Button("Find Next") { browser?.canvas?.step(.match, 1) }.keyboardShortcut("g")
                Button("Find Previous") { browser?.canvas?.step(.match, -1) }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
            }
            .disabled(browser?.isSearching != true)
        }
        CommandGroup(replacing: .sidebar) {
            Button(browser?.isShowing(.sidebar) == true ? "Hide Sidebar" : "Show Sidebar") { browser?.toggleSidebar() }
                .keyboardShortcut("s", modifiers: [.control, .command])
            Button(browser?.panes.list == true ? "Focus on Code" : "Show Lists") { browser?.toggleFocus() }
                .keyboardShortcut("\\")
            Button(browser?.isShowing(.files) == true ? "Hide Outline" : "Show Outline") { browser?.toggleFiles() }
                .keyboardShortcut("0", modifiers: [.option, .command]).disabled(browser?.hasFiles != true)
            Divider()
            Toggle("Side by Side", isOn: Bindable(preferences).isSplit)
            Toggle("Rendered Documents", isOn: Bindable(preferences).rendersDocuments)
            Toggle("Semantic Diff", isOn: Bindable(preferences).readsMeaning)
            Toggle("Smart Reading", isOn: Bindable(preferences).rules.isOn)
            Button("Open or Fold Next Group") { browser?.canvas?.toggleNearest() }.disabled(browser?.book == nil)
            Button("Larger Text") { preferences.zoom(1) }.keyboardShortcut("+")
            Button("Smaller Text") { preferences.zoom(-1) }.keyboardShortcut("-")
            Button("Standard Text") { preferences.fontSize = 14 }.keyboardShortcut("0")
            Divider()
            Button("Refresh") { browser?.refresh() }.keyboardShortcut("r")
            Divider()
        }
        CommandMenu("Go") {
            Button("Inbox") { browser?.go(.inbox) }.keyboardShortcut("1")
            ForEach(Array(Browser.Section.allCases.enumerated()), id: \.element) { index, section in
                Button(section.rawValue) { browser?.show(section) }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 2)))).disabled(browser?.repo == nil)
            }
            Divider()
            Button("Next Item") { browser?.move(1) }.keyboardShortcut("]")
            Button("Previous Item") { browser?.move(-1) }.keyboardShortcut("[")
            Group {
                Button("Next Commit in Pull Request") { browser?.stepCommit(1) }
                    .keyboardShortcut("]", modifiers: [.command, .shift])
                Button("Previous Commit in Pull Request") { browser?.stepCommit(-1) }
                    .keyboardShortcut("[", modifiers: [.command, .shift])
            }
            .disabled(browser?.reading?.pull == nil)
            Divider()
            step("Next Chapter", .chapter, 1, .downArrow, [.shift, .option, .command])
            step("Previous Chapter", .chapter, -1, .upArrow, [.shift, .option, .command])
            step("Next File", .file, 1, .downArrow, [.option, .command])
            step("Previous File", .file, -1, .upArrow, [.option, .command])
            step("Next Change", .edit, 1, .downArrow, [.control, .command])
            step("Previous Change", .edit, -1, .upArrow, [.control, .command])
            step("Next Comment", .thread, 1, .rightArrow, [.control, .command])
            step("Previous Comment", .thread, -1, .leftArrow, [.control, .command])
            step("Next Agent Note", .note, 1, .rightArrow, [.option, .command])
            step("Previous Agent Note", .note, -1, .leftArrow, [.option, .command])
            Button("Connected Agent Note") { browser?.canvas?.followLink() }
                .keyboardShortcut("l", modifiers: [.option, .command]).disabled(browser?.book == nil)
        }
        CommandMenu("Agent") { InsightItems(browser: browser, preferences: preferences) }
        CommandGroup(replacing: .help) {
            Button("Keyboard Shortcuts") { browser?.showsHelp.toggle() }.keyboardShortcut("/")
        }
    }

    private func step(
        _ title: String, _ step: Canvas.Step, _ direction: Int, _ key: KeyEquivalent, _ modifiers: EventModifiers
    ) -> some View {
        Button(title) { browser?.canvas?.step(step, direction) }
            .keyboardShortcut(key, modifiers: modifiers)
            .disabled(browser?.book == nil)
    }
}

extension Browser {
    static let keys: [(keys: String, title: String)] = [
        ("J  K", "Next or previous file"), ("⇧J  ⇧K", "Next or previous chapter"),
        ("N  P", "Next or previous change"), ("C  ⇧C", "Next or previous comment"),
        ("A  ⇧A", "Next or previous Agent note"), ("L", "Go to the connected Agent note, and back"),
        ("]  [", "Next or previous item in the list"), ("}  {", "Next or previous commit of the pull request"),
        ("⌘ click  ⇧ click", "Read several items together"), ("E", "Combined, or each commit after another"),
        ("Space  ⇧Space", "Page down or up"), ("S", "Side by side"), ("X", "Hide files not counted"),
        ("M", "Semantic diff or rendered document, or the source"), ("D", "Smart reading, or the exact diff"),
        ("I", "Open or fold the next group of folded lines"),
        ("V", "Mark the file as viewed and go to the next"), ("F", "Focus on code"), ("T", "Changes or conversation"),
        ("R", "Mark as reviewed"), ("O", "Open on GitHub"), ("G", "Ask Agent for a guide to the change"),
        ("/", "Find in changes"), ("⌘K", "Go to anything"), ("⌥⌘C", "Copy the selection with its file and lines"),
    ]

    func handle(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        guard modifiers.isEmpty, (event.window?.firstResponder as? NSTextView)?.isEditable != true,
            let key = event.charactersIgnoringModifiers?.lowercased()
        else { return false }
        if event.keyCode == 53 {
            if let list = event.window?.firstResponder as? ListView, list.isDragging || list.pressed != nil {
                list.cancelOperation(nil)
                return true
            }
            if let canvas = event.window?.firstResponder as? Canvas, canvas.selectionDrag != nil {
                canvas.cancelOperation(nil)
                return true
            }
            guard showsPalette || showsHelp || isSearching || drawer != nil, !showsProjects else { return false }
            (showsPalette, showsHelp) = (false, false)
            closeDrawer()
            endSearch()
            return true
        }
        guard !showsPalette, !showsProjects else { return false }
        let direction = event.modifierFlags.contains(.shift) ? -1 : 1
        switch key {
        case "]": move(1)
        case "[": move(-1)
        case "}": stepCommit(1)
        case "{": stepCommit(-1)
        case "e": if canArrange { setCombined(!isCombined) }
        case "f": toggleFocus()
        case "s": preferences.isSplit.toggle()
        case "x": preferences.hidesExcluded.toggle()
        case "d": preferences.rules.isOn.toggle()
        case "/": if book != nil { beginSearch() }
        case "?": showsHelp.toggle()
        case "o": webURL.map { _ = NSWorkspace.shared.open($0) }
        case "r": markReviewed()
        case "g": if mode == .changes { askGuide() }
        case "t": if book?.speaker != nil { mode = mode == .changes ? .conversation : .changes }
        default:
            guard book != nil, mode == .changes, let canvas else { return false }
            switch key {
            case "j": canvas.step(direction < 0 ? .chapter : .file, 1)
            case "k": canvas.step(direction < 0 ? .chapter : .file, -1)
            case "n": canvas.step(.edit, 1)
            case "p": canvas.step(.edit, -1)
            case "c": canvas.step(.thread, direction)
            case "a": canvas.step(.note, direction)
            case "l": canvas.followLink()
            case "v": canvas.toggleViewed()
            case "m": canvas.turnCurrent()
            case "i": canvas.toggleNearest()
            case " ": canvas.turnPage(CGFloat(direction))
            default: return false
            }
        }
        return true
    }
}

struct KeyboardHelp: View {
    var body: some View {
        // In a window too low for one column the keys stand in two.
        ViewThatFits(in: .vertical) {
            panel(columns: 1)
            panel(columns: 2)
        }
        .padding(.bottom, 24)
    }

    private func panel(columns: Int) -> some View {
        let count = (Browser.keys.count + columns - 1) / columns
        return HStack(alignment: .top, spacing: 40) {
            ForEach(0..<columns, id: \.self) { column in
                Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 9) {
                    ForEach(Browser.keys.dropFirst(column * count).prefix(count), id: \.keys) { item in
                        GridRow {
                            Text(item.keys).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.ink)
                            Text(item.title).font(.system(size: 13)).foregroundStyle(Color.muted)
                        }
                    }
                }
            }
        }
        .padding(24)
        .background(.regularMaterial, in: .rect(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.1)) }
        .shadow(color: .black.opacity(0.22), radius: 28, y: 12)
    }
}

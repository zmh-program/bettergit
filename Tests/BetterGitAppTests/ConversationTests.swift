import AppKit
import SwiftUI
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

@Test(arguments: [754.0, 620.0]) @MainActor func conversationKeepsHeaderClickable(width: CGFloat) async throws {
    try await withStore { store in
        let pull = PullRequest(
            slug: "test/one", number: 1, title: "Update project rules", author: "reader", state: "OPEN",
            body: "## Why\n\n"
                + String(repeating: "A long description with [links](https://example.com). ", count: 140),
            draft: false, updated: .now, base: "base", head: "head", baseBranch: "main", headBranch: "topic",
            additions: 12, deletions: 14, changedFiles: 1, commentCount: 3)
        let discussion = Discussion(comments: [], threads: [], lastReviewSHA: nil, head: pull.head, incomplete: false)
        let browser = browser(Fixture(talk: discussion, converse: { _ in discussion }), store)
        try await browser.openFromCLI(ReaderLaunch(repo: .fixture("one"), target: .pulls([pull])))
        let pane = ReaderPane(width: width, showsFiles: true)
            .ignoresSafeArea().environment(browser).environment(browser.library).environment(browser.preferences)
        let host = NSHostingView(rootView: pane)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 860),
            styleMask: [.titled, .fullSizeContentView, .resizable], backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.toolbar = NSToolbar(identifier: "main")
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none
        window.titlebarAppearsTransparent = true
        host.sizingOptions = []
        window.contentView = host
        defer { window.contentView = nil }

        @MainActor func hit(_ x: CGFloat, _ y: CGFloat) -> NSView? {
            host.layoutSubtreeIfNeeded()
            return host.hitTest(host.convert(NSPoint(x: x, y: y), to: host.superview))
        }

        // Check the mouse target, since an accessibility press bypasses views covering the buttons.
        let buttons: [CGFloat] = width >= 700 ? [50, 144, width - 26] : [29, width - 26]
        try await reach { browser.canvas?.enclosingScrollView != nil }
        let changes = try #require(browser.canvas?.enclosingScrollView)
        for mode: Browser.Mode in [.changes, .conversation, .changes] {
            browser.mode = mode
            try await reach {
                guard let view = hit(50, 200), let scroll = (view as? NSScrollView) ?? view.enclosingScrollView else {
                    return false
                }
                return (scroll === changes) == (mode == .changes)
            }
            for x in buttons {
                let target = try #require(hit(x, Chrome.titlebar / 2))
                #expect(!(target is NSScrollView) && target.enclosingScrollView == nil)
            }
        }
    }
}

@Test @MainActor func projectListFitsAtItsMinimumWidth() async throws {
    try await withStore { store in
        let browser = browser(Fixture(), store)
        let project = Repository.fixture("one")
        browser.library.choose([project])
        browser.go(.project(project))
        try await reach { browser.status == .ready }
        let pane = NSHostingController(
            rootView: ListPane(showsControls: false).environment(browser).environment(browser.library))
        for width: CGFloat in [304, 310, 316] {
            #expect(pane.sizeThatFits(in: NSSize(width: width, height: 700)).width == width)
        }
    }
}

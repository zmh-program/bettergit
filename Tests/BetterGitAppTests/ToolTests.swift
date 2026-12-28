import AppKit
import Testing

@testable import BetterGitApp

@Test @MainActor func folderOpensInTheEditorsAndTerminalsOnThisMac() {
    let found = ["dev.zed.Zed", "com.apple.Terminal", "com.microsoft.VSCode"]
    let tools = Tool.installed { bundle in
        found.contains(bundle) ? URL(fileURLWithPath: "/Applications/\(bundle).app") : nil
    }
    #expect(tools.map { $0.name } == ["Visual Studio Code", "Zed", "Terminal"])
    #expect(tools.map { $0.isTerminal } == [false, false, true])

    var opened: [String] = []
    let menu = NSMenu()
    menu.appendTools(tools, for: URL(fileURLWithPath: "/projects/one")) { url, tool in
        opened.append("\(url.path) in \(tool.name)")
    }
    let entry = menu.items.first
    #expect(entry?.title == "Open in")
    let choices = entry?.submenu?.items ?? []
    #expect(choices.map { $0.isSeparatorItem ? "-" : $0.title } == ["Visual Studio Code", "Zed", "-", "Terminal"])
    if let item = choices.last, let action = item.action {
        _ = (item.target as? NSObject)?.perform(action)
    }
    #expect(opened == ["/projects/one in Terminal"])

    let none = NSMenu()
    none.appendTools([], for: URL(fileURLWithPath: "/projects/one")) { _, _ in }
    #expect(none.items.isEmpty)
}

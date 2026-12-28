import AppKit

// A program that opens a folder to work in: an editor or a terminal. Only the ones on this Mac are offered.
struct Tool: Equatable {
    let name, bundle: String
    var isTerminal = false
    var location: URL?

    static let known: [Tool] = [
        Tool(name: "Cursor", bundle: "com.todesktop.230313mzl4w4u92"),
        Tool(name: "Visual Studio Code", bundle: "com.microsoft.VSCode"),
        Tool(name: "Zed", bundle: "dev.zed.Zed"),
        Tool(name: "Windsurf", bundle: "com.exafunction.windsurf"),
        Tool(name: "Xcode", bundle: "com.apple.dt.Xcode"),
        Tool(name: "Sublime Text", bundle: "com.sublimetext.4"),
        Tool(name: "Nova", bundle: "com.panic.Nova"),
        Tool(name: "Ghostty", bundle: "com.mitchellh.ghostty", isTerminal: true),
        Tool(name: "iTerm", bundle: "com.googlecode.iterm2", isTerminal: true),
        Tool(name: "Warp", bundle: "dev.warp.Warp-Stable", isTerminal: true),
        Tool(name: "Terminal", bundle: "com.apple.Terminal", isTerminal: true),
    ]

    @MainActor static func installed(
        find: (String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
    ) -> [Tool] {
        known.compactMap { tool in
            find(tool.bundle).map {
                Tool(name: tool.name, bundle: tool.bundle, isTerminal: tool.isTerminal, location: $0)
            }
        }
    }

    @MainActor static func open(_ url: URL, in tool: Tool) {
        guard let location = tool.location else { return }
        NSWorkspace.shared.open([url], withApplicationAt: location, configuration: NSWorkspace.OpenConfiguration())
    }
}

extension NSMenu {
    // Editors first, then terminals.
    @MainActor func appendTools(
        _ tools: [Tool] = Tool.installed(), for url: URL, open: @escaping @MainActor (URL, Tool) -> Void = Tool.open
    ) {
        guard !tools.isEmpty else { return }
        let choices = NSMenu()
        for (index, tool) in tools.enumerated() {
            if index > 0, tool.isTerminal, !tools[index - 1].isTerminal { choices.addItem(.separator()) }
            choices.append(tool.name) { open(url, tool) }
        }
        let item = NSMenuItem(title: "Open in", action: nil, keyEquivalent: "")
        item.submenu = choices
        addItem(item)
    }
}

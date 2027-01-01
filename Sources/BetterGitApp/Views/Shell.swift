import AppKit
import BetterGitCore
import SwiftUI

struct Shell: View {
    let library: Library
    let preferences: Preferences
    @State private var browser: Browser
    @PaneWidth("sidebarWidth") private var sidebarWidth = 200.0
    @PaneWidth("listWidth") private var listWidth = 316.0
    @PaneWidth("filesWidth") private var filesWidth = 264.0
    @State private var isDropping = false
    @State private var connection: Connection?

    init(library: Library, preferences: Preferences) {
        self.library = library
        self.preferences = preferences
        _browser = State(initialValue: Browser(library: library, preferences: preferences))
    }

    var body: some View {
        GeometryReader { panes(in: $0.size.width) }
            .background { SidebarMaterial().overlay { Color(nsColor: Theme.wash).allowsHitTesting(false) } }
            .overlay(alignment: .top) {
                ZStack(alignment: .top) {
                    if browser.showsPalette {
                        floating(Palette()) { browser.showsPalette = false }
                    } else if browser.showsHelp {
                        floating(KeyboardHelp()) { browser.showsHelp = false }
                    }
                }
                .animation(Motion.snap ?? Motion.fade, value: browser.showsPalette)
                .animation(Motion.snap ?? Motion.fade, value: browser.showsHelp)
            }
            .ignoresSafeArea()
            .frame(minWidth: 900, minHeight: 560)
            .background { WindowSetup(browser: browser) }
            .overlay { if isDropping { DropHint() } }
            .animation(Motion.fade, value: isDropping)
            .dropDestination(for: URL.self) { urls, _ in
                urls.forEach(browser.add)
                return !urls.isEmpty
            } isTargeted: {
                isDropping = $0
            }
            .sheet(isPresented: Bindable(browser).showsProjects) { ProjectChooser() }
            .sheet(item: Bindable(browser).settings) { ProjectSettings(repo: $0) }
            .environment(browser)
            .environment(library)
            .environment(preferences)
            .focusedSceneValue(browser)
            .readerLaunches(in: browser)
            .task {
                connection = Connection { [browser] in browser.recover() }
                browser.warm()
                // A request from another program may have opened something already.
                if !library.isSetUp, library.visitors.isEmpty { browser.showsProjects = true }
                await library.start()
            }
            .onChange(of: library.projects) { browser.warm() }
            .onChange(of: library.isRefreshing) { browser.warm() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                browser.refreshIfNeeded()
            }
    }

    // The code gets its final width at once, so it wraps once instead of on every frame of a sliding pane.
    private func panes(in width: Double) -> some View {
        let panes = browser.panes
        let space = Browser.Space(width: width, sidebar: sidebarWidth, list: listWidth, files: filesWidth)
        let list = space.lists
        let spare = space.spare(for: panes)
        let files = panes.files ? filesWidth : 0
        let room = space.room(for: panes)
        let showsSidebar = panes.list && panes.sidebar && room.sidebar
        let showsFiles = panes.files && room.files && browser.hasFiles
        let sidebar = showsSidebar ? sidebarWidth : 0
        return HStack(spacing: 0) {
            Sidebar()
                .overlay(alignment: .trailing) {
                    if showsSidebar {
                        PaneDivider(
                            width: $sidebarWidth, range: 170...320, limit: spare - files, standard: 200,
                            isVisible: false, onEnd: _sidebarWidth.keep)
                    }
                }
                .pane(width: sidebarWidth, isShown: showsSidebar, leaving: .leading)
            HStack(spacing: 0) {
                ListPane(showsControls: !showsSidebar)
                    .overlay(alignment: .trailing) {
                        if panes.list {
                            PaneDivider(
                                width: $listWidth, range: 304...520,
                                limit: spare + list - sidebar - (room.files ? files : 0), standard: 316,
                                onEnd: _listWidth.keep)
                        }
                    }
                    .pane(width: list, isShown: panes.list, leaving: .leading)
                ReaderPane(
                    width: width - sidebar - (panes.list ? list : 0) - (showsFiles ? filesWidth : 0),
                    showsFiles: showsFiles)
                Outline()
                    .overlay(alignment: .leading) {
                        if showsFiles {
                            PaneDivider(
                                width: $filesWidth, range: 240...460, limit: spare - sidebar, standard: 264,
                                isLeading: true, onEnd: _filesWidth.keep)
                        }
                    }
                    .pane(width: filesWidth, isShown: showsFiles, leaving: .trailing)
            }
            .background(Color.surface)
            .clipShape(
                UnevenRoundedRectangle(
                    topLeadingRadius: showsSidebar ? Chrome.radius : 0,
                    bottomLeadingRadius: showsSidebar ? Chrome.radius : 0, style: .continuous))
        }
        .overlay {
            if browser.drawer != nil { Color.clear.contentShape(.rect).onTapGesture(perform: browser.closeDrawer) }
        }
        .overlay(alignment: .leading) {
            if browser.drawer == .sidebar {
                Sidebar().frame(width: sidebarWidth).background(.thickMaterial).drawer(.leading)
            }
        }
        .overlay(alignment: .trailing) {
            if browser.drawer == .files, browser.hasFiles { Outline().frame(width: filesWidth).drawer(.trailing) }
        }
        .onChange(of: space, initial: true) { browser.space = space }
        .onChange(of: room, initial: true) { browser.room = room }
    }

    // A floating panel comes from just above its place and leaves by fading, quickly enough not to hold up typing.
    private func floating(_ content: some View, onDismiss: @escaping () -> Void) -> some View {
        ZStack(alignment: .top) {
            Color.clear.contentShape(.rect).onTapGesture(perform: onDismiss)
            content.padding(.top, 96)
        }
        .transition(
            Motion.isReduced
                ? .opacity
                : .asymmetric(
                    insertion: .opacity.combined(with: .scale(scale: 0.97, anchor: UnitPoint(x: 0.5, y: 0.25)))
                        .combined(with: .offset(y: -6)),
                    removal: .opacity))
    }
}

extension View {
    // A hidden pane waits just outside the window, so it returns at once with its scroll position and filter.
    fileprivate func pane(width: Double, isShown: Bool, leaving edge: HorizontalEdge) -> some View {
        frame(width: width)
            .frame(width: isShown ? width : 0, alignment: edge == .leading ? .trailing : .leading)
            .disabled(!isShown)
            .accessibilityHidden(!isShown)
    }

    fileprivate func drawer(_ edge: Edge) -> some View {
        let isLeading = edge == .leading
        let radius = Chrome.radius
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: isLeading ? 0 : radius, bottomLeadingRadius: isLeading ? 0 : radius,
            bottomTrailingRadius: isLeading ? radius : 0, topTrailingRadius: isLeading ? radius : 0, style: .continuous
        )
        return clipShape(shape)
            .overlay { shape.strokeBorder(Color.primary.opacity(0.08)) }
            .shadow(color: .black.opacity(0.2), radius: 24)
            .transition(.move(edge: edge).combined(with: .opacity))
    }
}

// Shown while a folder is held over the window.
private struct DropHint: View {
    var body: some View {
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: Chrome.radius - 4, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                .background(Color.primary.opacity(0.04), in: .rect(cornerRadius: Chrome.radius - 4, style: .continuous))
                .padding(6)
            Text("Drop a folder to add it to Projects")
                .font(.system(size: 13, weight: .medium)).foregroundStyle(Color.ink)
                .padding(.horizontal, 14).frame(height: 34)
                .background(.regularMaterial, in: .capsule)
                .overlay { Capsule().strokeBorder(Color.primary.opacity(0.1)) }
                .padding(.bottom, 28)
        }
        .allowsHitTesting(false)
        .transition(.opacity)
    }
}

struct PaneControls: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: browser.isFullScreen ? 12 : Chrome.controls, height: 1)
            IconButton(title: "Show Sidebar (⌃⌘S)", symbol: "sidebar.left") { browser.toggleSidebar() }
        }
    }
}

// The width of a pane follows the pointer while its edge is dragged and is saved once the edge is let go.
@propertyWrapper struct PaneWidth: DynamicProperty {
    @AppStorage private var saved: Double
    @State private var held: Double?

    init(wrappedValue: Double, _ key: String) { _saved = AppStorage(wrappedValue: wrappedValue, key) }

    var wrappedValue: Double {
        get { held ?? saved }
        nonmutating set { held = newValue }
    }

    var projectedValue: Binding<Double> { Binding(get: { wrappedValue }, set: { wrappedValue = $0 }) }

    func keep() {
        guard let held else { return }
        saved = held
        self.held = nil
    }
}

struct PaneDivider: View {
    @Binding var width: Double
    let range: ClosedRange<Double>
    let limit: Double
    let standard: Double
    var isLeading = false
    var isVisible = true
    let onEnd: () -> Void
    @State private var start: Double?

    var body: some View {
        let widest = max(range.lowerBound, min(range.upperBound, limit))
        Rectangle().fill(isVisible ? Color.hairline : .clear).frame(width: 1)
            .overlay {
                Color.clear.frame(width: 9).contentShape(.rect).pointerStyle(.columnResize)
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { drag in
                            let origin = start ?? width
                            start = origin
                            width = min(
                                widest,
                                max(
                                    range.lowerBound,
                                    origin + (isLeading ? -drag.translation.width : drag.translation.width))
                            ).rounded(.down)
                        }.onEnded { _ in
                            start = nil
                            onEnd()
                        }
                    )
                    .simultaneousGesture(
                        TapGesture(count: 2).onEnded {
                            width = min(widest, standard)
                            onEnd()
                        })
            }
    }
}

private struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

private struct WindowSetup: NSViewRepresentable {
    let browser: Browser

    func makeNSView(context: Context) -> Probe { Probe(browser) }
    func updateNSView(_ view: Probe, context: Context) {}

    final class Probe: NSView {
        private let browser: Browser
        private var monitor: Any?
        private var observers: [any NSObjectProtocol] = []

        init(_ browser: Browser) {
            self.browser = browser
            super.init(frame: .zero)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func viewWillMove(toWindow window: NSWindow?) {
            super.viewWillMove(toWindow: window)
            monitor.map(NSEvent.removeMonitor)
            observers.forEach(NotificationCenter.default.removeObserver)
            (monitor, observers) = (nil, [])
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            decorate(window)
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.window === self.window, browser.handle(event) else { return event }
                return nil
            }
            // An empty toolbar would cover the panes in full screen, where the title bar floats above the content.
            observe(NSWindow.willEnterFullScreenNotification, of: window) { [weak self] in
                window.toolbar = nil
                self?.browser.isFullScreen = true
            }
            observe(NSWindow.willExitFullScreenNotification, of: window) { [weak self] in
                self?.decorate(window)
                self?.browser.isFullScreen = false
            }
        }

        private func decorate(_ window: NSWindow) {
            window.toolbar = NSToolbar(identifier: "main")
            window.toolbarStyle = .unified
            window.titlebarSeparatorStyle = .none
            window.titlebarAppearsTransparent = true
        }

        private func observe(_ name: Notification.Name, of window: NSWindow, _ action: @escaping @MainActor () -> Void)
        {
            observers.append(
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { _ in
                    MainActor.assumeIsolated(action)
                })
        }
    }
}

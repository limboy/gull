import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// AppKit owns the lifecycle: one library window, plus a standalone window per
/// book opened from Finder or File › Open (re-opening a book focuses it).
@main
final class AppDelegate: NSObject, NSApplicationDelegate {
    static private(set) var shared: AppDelegate!

    private var libraryWindow: ReaderWindowController?
    private var bookWindows: [String: ReaderWindowController] = [:]
    private var openedBookAtLaunch = false

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        shared = delegate
        app.delegate = delegate
        app.run()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.build()
        NSWindow.allowsAutomaticWindowTabbing = false
        ReaderSettings.shared.applyAppearance()
        #if DEBUG
        // `-GullAppearance dark|light` previews a theme without changing the system's.
        switch UserDefaults.standard.string(forKey: "GullAppearance") {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: break
        }
        #endif
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let workspace = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                      NSWorkspace.sessionDidResignActiveNotification] {
            workspace.addObserver(self, selector: #selector(suspendReading(_:)), name: event, object: nil)
        }
        for event in [NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.addObserver(self, selector: #selector(resumeReading(_:)), name: event, object: nil)
        }
        if !openedBookAtLaunch { showLibrary() }
        AppUpdater.shared.start()
        Task { await LibraryStore.shared.refreshAll() }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { LibraryStore.shared.refreshOnActivation() }
        }
    }

    @objc private func suspendReading(_ notification: Notification) { ReadingTracker.shared.suspend() }

    @objc private func resumeReading(_ notification: Notification) {
        (NSApp.keyWindow?.windowController as? ReaderWindowController)?.updateReading()
    }

    func applicationDidBecomeActive(_ notification: Notification) { resumeReading(notification) }
    func applicationWillResignActive(_ notification: Notification) { ReadingTracker.shared.stop() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showLibrary() }
        return true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        ReadingTracker.shared.stop()
        ReadingActivityWindowController.shared.saveFrameIfOpen()
        ZLibraryWindowController.shared.saveFrameIfOpen()
        LibraryStore.shared.flush()
        HighlightStore.shared.flush()
        PositionStore.shared.flush()
        BookmarkStore.shared.flush()
        BookSettingsStore.shared.flush()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.isFileURL && BookFormat.isSupported(url) {
            openedBookAtLaunch = true
            openBook(url)
        }
    }

    // MARK: Windows

    @objc func showLibrary(_ sender: Any? = nil) {
        if libraryWindow == nil {
            libraryWindow = ReaderWindowController(kind: .library)
        }
        libraryWindow?.showWindow(nil)
        libraryWindow?.window?.makeKeyAndOrderFront(nil)
    }

    func openBook(_ url: URL) {
        let path = url.standardizedFileURL.path
        guard FileManager.default.fileExists(atPath: path) else { return }
        // Feeds File › Open Recent, the Dock menu, and the system's Recent Items.
        NSDocumentController.shared.noteNewRecentDocumentURL(URL(fileURLWithPath: path))
        if let existing = bookWindows[path] {
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }
        let controller = ReaderWindowController(kind: .book(path))
        bookWindows[path] = controller
        controller.onClose = { [weak self] in self?.bookWindows[path] = nil }
        controller.showWindow(nil)
    }

    @objc func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = BookFormat.supportedExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.begin { [weak self] response in
            guard response == .OK else { return }
            for url in panel.urls { self?.openBook(url) }
        }
    }
}

/// A library or standalone book window. It sits in the responder chain, so it
/// answers the reader commands in the menu bar for its own model.
final class ReaderWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    enum Kind: Equatable {
        case library
        case book(String)
    }

    let kind: Kind
    let model: ReaderModel
    let state = WindowState()
    var onClose: (() -> Void)?

    init(kind: Kind) {
        self.kind = kind
        model = ReaderModel(standalone: kind != .library)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 780),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .automatic
        window.minSize = NSSize(width: 500, height: 530)
        window.tabbingMode = .disallowed

        let root: AnyView
        switch kind {
        case .library:
            root = AnyView(LibraryWindowView(model: model, state: state))
        case .book(let path):
            root = AnyView(BookWindowView(model: model))
            window.title = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        }
        let hosting = NSHostingController(rootView: root)
        hosting.sceneBridgingOptions = [.toolbars, .title]
        window.contentViewController = hosting
        window.setContentSize(NSSize(width: 1100, height: 780))

        super.init(window: window)
        window.delegate = self
        model.onReadingChange = { [weak self] in self?.updateReading() }

        switch kind {
        case .library:
            window.setFrameAutosaveName("LibraryWindow")
            if !window.setFrameUsingName("LibraryWindow") { window.center() }
        case .book(let path):
            window.setFrameAutosaveName("BookWindow")
            if NSApp.windows.contains(where: { $0.isVisible && $0 !== window }) {
                window.setFrameUsingName("BookWindow")
                window.cascadeTopLeft(from: NSPoint(x: window.frame.minX + 24, y: window.frame.maxY - 24))
            } else if !window.setFrameUsingName("BookWindow") {
                window.center()
            }
            model.open(path)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func updateReading() {
        guard window?.isKeyWindow == true, NSApp.isActive else { return }
        guard model.readyForReading, !model.highlightKey.isEmpty else {
            ReadingTracker.shared.stop()
            return
        }
        ReadingTracker.shared.start(key: model.highlightKey, title: model.title)
    }

    func windowDidBecomeKey(_ notification: Notification) { updateReading() }
    func windowDidResignKey(_ notification: Notification) { ReadingTracker.shared.stop() }

    func windowWillClose(_ notification: Notification) {
        if case .book = kind {
            model.close()
            onClose?()
        }
        PositionStore.shared.flush()
    }

    // MARK: Commands

    @objc func toggleLibrarySidebar(_ sender: Any?) { state.toggleSidebar() }

    @objc func showContents(_ sender: Any?) { model.openPanel = .toc }
    @objc func showHighlights(_ sender: Any?) { model.openPanel = .highlights }
    @objc func findInBook(_ sender: Any?) { model.focusSearch() }
    @objc func showBookmarks(_ sender: Any?) { model.openPanel = .bookmarks }
    @objc func goBack(_ sender: Any?) { model.goBack() }
    @objc func goForward(_ sender: Any?) { model.goForward() }
    @objc func toggleBookmark(_ sender: Any?) { model.toggleBookmark() }
    @objc func highlightSelectionCommand(_ sender: Any?) { model.highlightSelection() }
    @objc func lookUpSelectionCommand(_ sender: Any?) { model.lookUpSelection() }

    @objc func addBookFolder(_ sender: Any?) { LibraryStore.shared.addFolderFromPanel(window: window) }

    @objc func biggerText(_ sender: Any?) { model.stepFontSize(1) }
    @objc func smallerText(_ sender: Any?) { model.stepFontSize(-1) }
    @objc func toggleChapterScrollbar(_ sender: Any?) { model.toggleChapterScrollbar() }
    @objc func toggleFullWidth(_ sender: Any?) { model.toggleFullWidth() }
    @objc func togglePaginated(_ sender: Any?) { model.togglePaginated() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleLibrarySidebar(_:)):
            item.title = state.columnVisibility == .detailOnly ? "Show library" : "Hide library"
            return kind == .library
        case #selector(addBookFolder(_:)):
            return kind == .library
        case #selector(highlightSelectionCommand(_:)), #selector(lookUpSelectionCommand(_:)), #selector(findInBook(_:)),
             #selector(showContents(_:)), #selector(showHighlights(_:)), #selector(showBookmarks(_:)):
            return model.hasBook
        case #selector(goBack(_:)):
            return model.canGoBack
        case #selector(goForward(_:)):
            return model.canGoForward
        case #selector(toggleBookmark(_:)):
            item.title = model.visibleBookmarks.isEmpty ? "Add bookmark" : "Remove bookmark"
            return model.hasBook
        case #selector(biggerText(_:)), #selector(smallerText(_:)):
            return model.hasBook && !model.isPDF
        case #selector(toggleChapterScrollbar(_:)):
            item.state = model.layout.chapterScrollbar ? .on : .off
            return model.hasBook
        case #selector(toggleFullWidth(_:)):
            item.state = model.layout.fullWidth ? .on : .off
            return model.hasBook && !model.isPDF
        case #selector(togglePaginated(_:)):
            item.state = model.layout.paginated ? .on : .off
            return model.hasBook && !model.isPDF
        default:
            return true
        }
    }
}

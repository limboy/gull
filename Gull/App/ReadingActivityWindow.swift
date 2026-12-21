import AppKit
import SwiftUI

final class ReadingActivityWindowController: NSWindowController, NSWindowDelegate {
    static let shared = ReadingActivityWindowController()

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: true)
        window.title = "Reading activity"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc func show(_ sender: Any?) {
        guard let window else { return }
        if window.contentViewController == nil {
            let size = window.frame.size
            window.contentViewController = NSHostingController(rootView: ReadingActivityView())
            window.setFrame(NSRect(origin: .zero, size: size), display: false)
            if !window.setFrameUsingName("ReadingActivityWindow") { window.center() }
        }
        window.makeKeyAndOrderFront(nil)
    }

    func saveFrameIfOpen() {
        guard let window, window.contentViewController != nil else { return }
        window.saveFrame(usingName: "ReadingActivityWindow")
    }

    func windowWillClose(_ notification: Notification) {
        saveFrameIfOpen()
        // Avoid recalculating charts on every checkpoint while closed.
        window?.contentViewController = nil
    }
}

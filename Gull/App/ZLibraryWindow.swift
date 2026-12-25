import AppKit
import Foundation
import SwiftUI

final class ZLibraryWindowController: NSWindowController, NSWindowDelegate {
    static let shared = ZLibraryWindowController()

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: true)
        window.title = "Z-Library"
        window.minSize = NSSize(width: 620, height: 460)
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
            window.contentViewController = NSHostingController(rootView: ZLibraryView())
            window.setFrame(NSRect(origin: .zero, size: size), display: false)
            if !window.setFrameUsingName("ZLibraryWindow") { window.center() }
        }
        window.makeKeyAndOrderFront(nil)
        Task { await ZLibraryStore.shared.refreshProfile() }
    }

    func saveFrameIfOpen() {
        guard let window, window.contentViewController != nil else { return }
        window.saveFrame(usingName: "ZLibraryWindow")
    }

    func windowWillClose(_ notification: Notification) {
        saveFrameIfOpen()
        window?.contentViewController = nil
    }
}

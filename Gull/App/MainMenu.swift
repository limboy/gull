import AppKit
import Sparkle

/// The menu bar, built in code. Reader commands target the first responder and
/// are answered by the key window's `ReaderWindowController`.
enum MainMenu {
    static func build() -> NSMenu {
        let main = NSMenu()
        main.addItem(submenu(appMenu()))
        main.addItem(submenu(fileMenu()))
        main.addItem(submenu(editMenu()))
        main.addItem(submenu(viewMenu()))
        main.addItem(submenu(goMenu()))
        let window = windowMenu()
        main.addItem(submenu(window))
        NSApp.windowsMenu = window
        let help = NSMenu(title: "Help")
        main.addItem(submenu(help))
        NSApp.helpMenu = help
        return main
    }

    private static func submenu(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    private static func item(_ title: String, _ action: Selector?, _ key: String = "",
                             _ modifiers: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = target
        return item
    }

    private static func appMenu() -> NSMenu {
        let menu = NSMenu(title: "Gull")
        menu.addItem(item("About Gull", #selector(AboutWindowController.show(_:)), target: AboutWindowController.shared))
        menu.addItem(item("Check for updates…", #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
                          target: AppUpdater.shared.menuTarget))
        menu.addItem(.separator())
        menu.addItem(item("Settings…", #selector(SettingsWindowController.show(_:)), ",",
                          target: SettingsWindowController.shared))
        menu.addItem(.separator())
        let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        services.submenu = NSMenu(title: "Services")
        NSApp.servicesMenu = services.submenu
        menu.addItem(services)
        menu.addItem(.separator())
        menu.addItem(item("Hide Gull", #selector(NSApplication.hide(_:)), "h"))
        menu.addItem(item("Hide others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        menu.addItem(item("Show all", #selector(NSApplication.unhideAllApplications(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Quit Gull", #selector(NSApplication.terminate(_:)), "q"))
        return menu
    }

    private static func fileMenu() -> NSMenu {
        let menu = NSMenu(title: "File")
        menu.addItem(item("Open…", #selector(AppDelegate.openDocument(_:)), "o", target: AppDelegate.shared))
        let recent = NSMenu(title: "Open recent")
        recent.delegate = RecentBooksMenu.shared
        menu.addItem(submenu(recent))
        menu.addItem(item("Add book folder…", #selector(ReaderWindowController.addBookFolder(_:)), "o", [.command, .shift]))
        menu.addItem(item("Show library", #selector(AppDelegate.showLibrary(_:)), "l", [.command, .shift],
                          target: AppDelegate.shared))
        menu.addItem(.separator())
        menu.addItem(item("Close", #selector(NSWindow.performClose(_:)), "w"))
        return menu
    }

    private static func editMenu() -> NSMenu {
        let menu = NSMenu(title: "Edit")
        menu.addItem(item("Undo", Selector(("undo:")), "z"))
        menu.addItem(item("Redo", Selector(("redo:")), "z", [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(item("Cut", #selector(NSText.cut(_:)), "x"))
        menu.addItem(item("Copy", #selector(NSText.copy(_:)), "c"))
        menu.addItem(item("Paste", #selector(NSText.paste(_:)), "v"))
        menu.addItem(item("Select all", #selector(NSText.selectAll(_:)), "a"))
        menu.addItem(.separator())
        menu.addItem(item("Highlight selection", #selector(ReaderWindowController.highlightSelectionCommand(_:)), "h", [.command, .control]))
        menu.addItem(item("Look up", #selector(ReaderWindowController.lookUpSelectionCommand(_:)), "d", [.command, .control]))
        menu.addItem(item("Find in book", #selector(ReaderWindowController.findInBook(_:)), "f"))
        return menu
    }

    private static func viewMenu() -> NSMenu {
        let menu = NSMenu(title: "View")
        menu.addItem(item("Hide library", #selector(ReaderWindowController.toggleLibrarySidebar(_:)), "s", [.command, .control]))
        menu.addItem(.separator())
        menu.addItem(item("Contents", #selector(ReaderWindowController.showContents(_:)), "1", [.command, .option]))
        menu.addItem(item("Highlights", #selector(ReaderWindowController.showHighlights(_:)), "2", [.command, .option]))
        menu.addItem(item("Search", #selector(ReaderWindowController.findInBook(_:)), "3", [.command, .option]))
        menu.addItem(item("Bookmarks", #selector(ReaderWindowController.showBookmarks(_:)), "4", [.command, .option]))
        menu.addItem(.separator())
        menu.addItem(item("Reading activity", #selector(ReadingActivityWindowController.show(_:)), "5",
                          [.command, .option], target: ReadingActivityWindowController.shared))
        menu.addItem(item("Z-Library…", #selector(ZLibraryWindowController.show(_:)), "6",
                          [.command, .option], target: ZLibraryWindowController.shared))
        menu.addItem(.separator())
        menu.addItem(item("Bigger text", #selector(ReaderWindowController.biggerText(_:)), "+"))
        menu.addItem(item("Smaller text", #selector(ReaderWindowController.smallerText(_:)), "-"))
        menu.addItem(item("Paginated", #selector(ReaderWindowController.togglePaginated(_:)), "p", [.command, .control]))
        menu.addItem(item("Full width", #selector(ReaderWindowController.toggleFullWidth(_:))))
        menu.addItem(item("Chapter scrollbar", #selector(ReaderWindowController.toggleChapterScrollbar(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Enter full screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]))
        return menu
    }

    private static func goMenu() -> NSMenu {
        let menu = NSMenu(title: "Go")
        menu.addItem(item("Back", #selector(ReaderWindowController.goBack(_:)), "["))
        menu.addItem(item("Forward", #selector(ReaderWindowController.goForward(_:)), "]"))
        menu.addItem(.separator())
        menu.addItem(item("Add bookmark", #selector(ReaderWindowController.toggleBookmark(_:)), "b"))
        return menu
    }

    private static func windowMenu() -> NSMenu {
        let menu = NSMenu(title: "Window")
        menu.addItem(item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"))
        menu.addItem(item("Zoom", #selector(NSWindow.performZoom(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Bring all to front", #selector(NSApplication.arrangeInFront(_:)), target: NSApp))
        return menu
    }
}

/// File › Open Recent: books opened with File › Open or from Finder, newest
/// first, rebuilt from the system's recent documents each time it opens.
final class RecentBooksMenu: NSObject, NSMenuDelegate {
    static let shared = RecentBooksMenu()

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let urls = NSDocumentController.shared.recentDocumentURLs
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        for url in urls {
            let item = NSMenuItem(title: FileManager.default.displayName(atPath: url.path),
                                  action: #selector(openRecent(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
            item.toolTip = url.path
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            menu.addItem(item)
        }
        if !urls.isEmpty { menu.addItem(.separator()) }
        let clear = NSMenuItem(title: "Clear menu", action: urls.isEmpty ? nil : #selector(clear(_:)), keyEquivalent: "")
        clear.target = self
        menu.addItem(clear)
    }

    @objc private func openRecent(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        AppDelegate.shared.openBook(url)
    }

    @objc private func clear(_ sender: Any?) {
        NSDocumentController.shared.clearRecentDocuments(sender)
    }
}

import AppKit
import WebKit

/// Owns the window's `WKWebView` and translates between `ReaderModel` and the
/// page runtime in `reader.js`.
final class WebReaderController: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    let webView: ReaderWebView
    private weak var model: ReaderModel?
    private var pageReady = false
    private var pendingLoad: [String: Any]?
    private var appliedStyle: ReadingStyle?
    private var appliedHideScrollbar: Bool?

    private static let schemeHandler = ReaderSchemeHandler()
    private static let readerURL = URL(string: "\(ResourceURL.origin)/reader.html")!

    init(model: ReaderModel) {
        self.model = model
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(Self.schemeHandler, forURLScheme: ResourceURL.scheme)
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.isTextInteractionEnabled = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.suppressesIncrementalRendering = false
        webView = ReaderWebView(frame: .zero, configuration: configuration)
        super.init()

        configuration.userContentController.add(WeakScriptMessageHandler(self), name: "gull")
        webView.navigationDelegate = self
        webView.allowsLinkPreview = false
        webView.allowsMagnification = false
        webView.allowsBackForwardNavigationGestures = false
        webView.setValue(false, forKey: "drawsBackground")
        webView.underPageBackgroundColor = .clear
        webView.unregisterDraggedTypes()
        webView.onHighlight = { [weak self] color in self?.model?.highlightSelection(color: color) }
        webView.onRemoveHighlight = { [weak self] id in self?.model?.removeHighlight(id) }
        webView.onSetHighlightColor = { [weak self] id, color in self?.model?.setHighlightColor(id, color) }
        webView.onEditNote = { [weak self] id in self?.model?.editNote(id) }
        webView.onCopyCitation = { [weak self] in
            guard let self else { return }
            let view = self.webView
            if let id = view.contextHighlightId, view.contextText.isEmpty, let highlight = self.model?.highlight(id) {
                self.model?.copyWithCitation(highlight)
            } else {
                self.model?.copyWithCitation(text: view.contextText, chapterId: view.contextChapterId, offset: view.contextOffset)
            }
        }
        webView.highlightLookup = { [weak self] id in self?.model?.highlight(id) }
        webView.currentHighlightColor = { [weak self] in self?.model?.highlightColor ?? .yellow }
        webView.onSearch = { [weak self] text in self?.model?.searchInBook(text) }
        webView.onLookUp = { [weak self] point in self?.lookUp(at: point) }
        #if DEBUG
        webView.isInspectable = true
        #endif
        webView.load(URLRequest(url: Self.readerURL))
    }

    // MARK: Commands

    private func call(_ body: String, _ arguments: [String: Any] = [:]) {
        guard pageReady else { return }
        webView.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page) { result in
            if case .failure(let error) = result { NSLog("Gull reader: \(error.localizedDescription)") }
        }
    }

    func load(token: String, position: ReadingPosition?, highlights: [Highlight], searchTerms: [String], style: ReadingStyle) {
        let settings = ReaderSettings.shared
        let positionValue: [String: Any] = position.map(Self.dictionary) ?? [:]
        let config: [String: Any] = [
            "contentURL": ResourceURL.content(token: token),
            "position": positionValue,
            "highlights": highlights.map(Self.dictionary),
            "style": Self.dictionary(style),
            "hideScrollbar": settings.chapterScrollbar,
            "searchTerms": searchTerms,
        ]
        appliedStyle = style
        appliedHideScrollbar = settings.chapterScrollbar
        if pageReady { call("Gull.load(config)", ["config": config]) } else { pendingLoad = config }
        webView.window?.makeFirstResponder(webView)
    }

    func apply(style: ReadingStyle, hideScrollbar: Bool) {
        // WebKit fills the areas the page doesn't cover (the obscured strip under the
        // chapter scrollbar, overscroll) with this, so it takes the theme's page color.
        webView.underPageBackgroundColor = NSColor(hex: style.theme.background)
        if style != appliedStyle {
            appliedStyle = style
            call("Gull.setStyle(style)", ["style": Self.dictionary(style)])
        }
        if hideScrollbar != appliedHideScrollbar {
            appliedHideScrollbar = hideScrollbar
            call("Gull.setScrollbarHidden(hidden)", ["hidden": hideScrollbar])
        }
    }

    /// How much of the web view's top the toolbar covers. The chapter scrollbar needs no
    /// inset: it fits in the page's side padding (and WebKit would draw an opaque panel
    /// over an obscured trailing edge).
    func setTopInset(_ top: CGFloat) {
        guard webView.obscuredContentInsets.top != top else { return }
        webView.obscuredContentInsets = NSEdgeInsets(top: top, left: 0, bottom: 0, right: 0)
    }

    func scrollToHref(_ href: String) { call("Gull.scrollToHref(href, null)", ["href": href]) }
    func scrollTo(offset: Double) { call("Gull.scrollToOffset(top)", ["top": offset]) }
    func setSearchTerms(_ terms: [String]) { call("Gull.setSearchTerms(terms)", ["terms": terms]) }
    func highlightSelection(color: HighlightColor) { call("Gull.highlightSelection(color)", ["color": color.rawValue]) }
    func removeHighlight(_ id: String) { call("Gull.removeHighlight(id)", ["id": id]) }

    func updateHighlight(_ highlight: Highlight) {
        call("Gull.updateHighlight(id, changes)", [
            "id": highlight.id, "changes": ["color": highlight.style.rawValue, "note": highlight.note ?? ""],
        ])
    }

    func go(to position: ReadingPosition) {
        call("Gull.goToPosition(position)", ["position": Self.dictionary(position)])
    }

    /// The highlight's first line in the view's coordinates (below the toolbar), for the note popover.
    func highlightRect(_ id: String, completion: @escaping (CGRect?) -> Void) {
        evaluate("return Gull.highlightRect(id)", ["id": id]) { completion(Self.rect($0)) }
    }

    func snippetAtTop(completion: @escaping (String) -> Void) {
        evaluate("return Gull.snippetAtTop()") { completion($0 as? String ?? "") }
    }

    private func evaluate(_ body: String, _ arguments: [String: Any] = [:], completion: @escaping (Any?) -> Void) {
        guard pageReady else { completion(nil); return }
        webView.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page) { result in
            switch result {
            case .success(let value): completion(value)
            case .failure(let error):
                NSLog("Gull reader: \(error.localizedDescription)")
                completion(nil)
            }
        }
    }

    /// Shows the system dictionary popover for the selection, as ⌃⌘D does in native text views.
    func lookUpSelection() { showDefinition("return Gull.selectionForLookUp()") }

    /// Shows the dictionary popover for the selection or word at `point` (three-finger tap).
    private func lookUp(at point: NSPoint) {
        showDefinition("return Gull.lookUpAt(x, y)", ["x": point.x, "y": point.y])
    }

    private func showDefinition(_ body: String, _ arguments: [String: Any] = [:]) {
        guard pageReady else { return }
        webView.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page) { [weak self] result in
            guard let self, case .success(let value) = result, let dict = value as? [String: Any],
                  let text = dict["text"] as? String else { return }
            func number(_ key: String) -> Double { (dict[key] as? NSNumber)?.doubleValue ?? 0 }
            let size = number("fontSize")
            let font = NSFont(name: dict["fontFamily"] as? String ?? "", size: size) ?? .systemFont(ofSize: size)
            // The page's coordinates match the (flipped) web view's; the popover wants the text baseline.
            let baseline = NSPoint(x: number("x"), y: number("bottom") + font.descender)
            webView.showDefinition(for: NSAttributedString(string: text, attributes: [.font: font]), at: baseline)
        }
    }

    func jumpToSearchResult(_ result: SearchIndex.Result) {
        call("Gull.jumpToSearchResult(chapterId, href, term, matchIndex)", [
            "chapterId": result.chapterId, "href": result.href, "term": result.term, "matchIndex": result.matchIndex,
        ])
    }

    func jumpToHighlight(_ highlight: Highlight) {
        call("Gull.jumpToHighlight(id, chapterId)", ["id": highlight.id, "chapterId": highlight.chapterId])
    }

    private static func dictionary(_ position: ReadingPosition) -> [String: Any] {
        var value: [String: Any] = ["progress": position.progress]
        if let chapterId = position.chapterId { value["chapterId"] = chapterId }
        if let ratio = position.ratio { value["ratio"] = ratio }
        return value
    }

    private static func position(from value: Any?) -> ReadingPosition? {
        guard let dict = value as? [String: Any] else { return nil }
        return ReadingPosition(progress: (dict["progress"] as? NSNumber)?.doubleValue ?? 0,
                               chapterId: dict["chapterId"] as? String, ratio: (dict["ratio"] as? NSNumber)?.doubleValue)
    }

    private static func dictionary(_ style: ReadingStyle) -> [String: Any] {
        ["fontFamily": style.fontFamily, "fontSize": style.fontSize, "lineHeight": style.lineHeight,
         "paraSpacing": style.paraSpacing, "fullWidth": style.fullWidth, "paginated": style.paginated,
         "theme": ["dark": style.theme.isDark, "background": style.theme.background, "text": style.theme.text, "secondary": style.theme.secondary,
                   "accent": style.theme.accent, "border": style.theme.border]]
    }

    private static func dictionary(_ highlight: Highlight) -> [String: Any] {
        var value: [String: Any] = [
            "id": highlight.id, "chapterId": highlight.chapterId, "start": highlight.start, "end": highlight.end,
            "text": highlight.text, "createdAt": highlight.createdAt,
        ]
        if let prefix = highlight.prefix { value["prefix"] = prefix }
        if let suffix = highlight.suffix { value["suffix"] = suffix }
        if let note = highlight.note { value["note"] = note }
        value["color"] = highlight.style.rawValue
        return value
    }

    private static func highlight(from value: Any?) -> Highlight? {
        guard let dict = value as? [String: Any], let id = dict["id"] as? String,
              let chapterId = dict["chapterId"] as? String else { return nil }
        return Highlight(
            id: id, chapterId: chapterId,
            start: (dict["start"] as? NSNumber)?.intValue ?? 0, end: (dict["end"] as? NSNumber)?.intValue ?? 0,
            text: dict["text"] as? String ?? "", prefix: dict["prefix"] as? String, suffix: dict["suffix"] as? String,
            createdAt: (dict["createdAt"] as? NSNumber)?.doubleValue ?? Date.now.timeIntervalSince1970 * 1000,
            note: dict["note"] as? String, color: dict["color"] as? String)
    }

    private static func rect(_ value: Any?) -> CGRect? {
        guard let dict = value as? [String: Any] else { return nil }
        func number(_ key: String) -> Double { (dict[key] as? NSNumber)?.doubleValue ?? 0 }
        return CGRect(x: number("x"), y: number("y"), width: number("width"), height: number("height"))
    }

    // MARK: Messages from the page

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, message.frameInfo.securityOrigin.protocol == ResourceURL.scheme,
              let body = message.body as? [String: Any], let type = body["type"] as? String, let model
        else { return }
        let number = { (key: String) in (body[key] as? NSNumber)?.doubleValue ?? 0 }

        switch type {
        case "ready":
            pageReady = true
            if let pendingLoad {
                self.pendingLoad = nil
                call("Gull.load(config)", ["config": pendingLoad])
            }
        case "rendered":
            model.readerRendered()
        case "layout":
            let targets = (body["targets"] as? [[String: Any]] ?? []).compactMap { item -> (Int, Double)? in
                guard let index = (item["index"] as? NSNumber)?.intValue,
                      let top = (item["top"] as? NSNumber)?.doubleValue else { return nil }
                return (index, top)
            }
            let chapters = (body["chapters"] as? [[String: Any]] ?? []).compactMap { item -> (String, Double)? in
                guard let id = item["id"] as? String, let top = (item["top"] as? NSNumber)?.doubleValue else { return nil }
                return (id, top)
            }
            var offsets: [String: Double] = [:]
            for item in body["highlights"] as? [[String: Any]] ?? [] {
                if let id = item["id"] as? String, let top = (item["top"] as? NSNumber)?.doubleValue { offsets[id] = top }
            }
            model.readerLayout(height: number("height"), viewport: number("viewport"),
                               targets: targets.map { (index: $0.0, top: $0.1) },
                               chapters: chapters.map { (id: $0.0, top: $0.1) },
                               highlightOffsets: offsets)
        case "scroll":
            let position = ReadingPosition(
                progress: number("progress"), chapterId: body["chapterId"] as? String, ratio: number("ratio"))
            let end = ReadingPosition(
                progress: number("progress"), chapterId: body["endChapterId"] as? String, ratio: number("endRatio"))
            model.readerScrolled(top: number("top"), height: number("height"), viewport: number("viewport"),
                                 position: position, end: end)
        case "jumped":
            if let from = Self.position(from: body["from"]) { model.readerJumped(from: from) }
        case "contextMenu":
            webView.contextHighlightId = body["highlightId"] as? String
            webView.contextText = body["text"] as? String ?? ""
            webView.contextChapterId = body["chapterId"] as? String
            webView.contextOffset = (body["offset"] as? NSNumber)?.doubleValue
        case "highlightCreated":
            if let highlight = Self.highlight(from: body["highlight"]) {
                model.addHighlight(highlight, replacing: body["removedIds"] as? [String] ?? [],
                                   offset: (body["top"] as? NSNumber)?.doubleValue)
            }
        case "highlightsRepaired":
            model.repairHighlights((body["highlights"] as? [Any] ?? []).compactMap(Self.highlight(from:)))
        case "footnote":
            if let text = body["text"] as? String, let rect = Self.rect(body["rect"]) {
                model.footnote = FootnoteState(text: text, rect: rect)
            }
        case "dismissFootnote":
            if model.footnote != nil { model.footnote = nil }
        case "openExternal":
            if let string = body["url"] as? String, let url = URL(string: string),
               ["http", "https", "mailto", "tel"].contains(url.scheme?.lowercased() ?? "") {
                NSWorkspace.shared.open(url)
            }
        case "error":
            NSLog("Gull reader error: \(body["message"] as? String ?? "")")
        default:
            break
        }
    }

    // MARK: Navigation policy

    /// The page is a single document; links are handled by the runtime and
    /// never navigate the web view.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        if action.navigationType == .other, action.request.url == Self.readerURL, action.targetFrame?.isMainFrame == true {
            return .allow
        }
        return .cancel
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // Recover from a crashed content process by reloading the shell and the book.
        pageReady = false
        webView.load(URLRequest(url: Self.readerURL))
        if let model, let path = model.filePath {
            model.open(nil)
            model.open(path)
        }
    }
}

/// `WKUserContentController` retains its handlers; this breaks the cycle.
private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?

    init(_ target: any WKScriptMessageHandler) { self.target = target }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}

/// Adds the reader's own items to the context menu — Highlight (with a color
/// submenu), note, color and removal for an existing highlight, Copy with
/// Citation, Search in Book — and drops items that make no sense in a reader
/// (Reload, Back, Forward).
final class ReaderWebView: WKWebView {
    var onHighlight: ((HighlightColor?) -> Void)?
    var onRemoveHighlight: ((String) -> Void)?
    var onSetHighlightColor: ((String, HighlightColor) -> Void)?
    var onEditNote: ((String) -> Void)?
    var onCopyCitation: (() -> Void)?
    var onSearch: ((String) -> Void)?
    var onLookUp: ((NSPoint) -> Void)?
    var highlightLookup: ((String) -> Highlight?)?
    var currentHighlightColor: (() -> HighlightColor)?
    /// What the last right-click landed on, reported by the page just before the
    /// menu opens: a highlight, the selected text, and where it sits in the book.
    var contextHighlightId: String?
    var contextText = ""
    var contextChapterId: String?
    var contextOffset: Double?

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        let unwanted = ["WKMenuItemIdentifierReload", "WKMenuItemIdentifierGoBack", "WKMenuItemIdentifierGoForward",
                        "WKMenuItemIdentifierOpenLinkInNewWindow", "WKMenuItemIdentifierDownloadLinkedFile",
                        "WKMenuItemIdentifierOpenImageInNewWindow", "WKMenuItemIdentifierDownloadImage"]
        for item in menu.items where unwanted.contains(item.identifier?.rawValue ?? "") { menu.removeItem(item) }
        let hasSelection = menu.items.contains { $0.identifier?.rawValue == "WKMenuItemIdentifierCopy" }
        let hasText = hasSelection && !contextText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var items: [NSMenuItem] = []
        if let id = contextHighlightId, let highlight = highlightLookup?(id) {
            items.append(menuItem(highlight.hasNote ? "Edit Note…" : "Add Note…", "note.text", #selector(editNoteFromMenu)))
            items.append(HighlightMenus.colorMenu(selected: highlight.style, target: self,
                                                  action: #selector(colorFromMenu(_:))))
            items.append(menuItem("Remove Highlight", "eraser", #selector(removeHighlightFromMenu)))
        } else if hasSelection {
            let highlight = menuItem("Highlight", "highlighter", #selector(highlightFromMenu))
            items.append(highlight)
            let color = HighlightMenus.colorMenu(selected: currentHighlightColor?() ?? .yellow, target: self,
                                                 action: #selector(highlightWithColorFromMenu(_:)), title: "Highlight As")
            items.append(color)
        }
        if hasText || contextHighlightId != nil {
            items.append(menuItem("Copy with Citation", "quote.opening", #selector(copyCitationFromMenu)))
        }
        if hasText {
            items.append(menuItem("Search in Book", "magnifyingglass", #selector(searchFromMenu)))
        }
        if !items.isEmpty { menu.insertItem(.separator(), at: 0) }
        for (index, item) in items.enumerated() { menu.insertItem(item, at: index) }
        while menu.items.first?.isSeparatorItem == true { menu.removeItem(at: 0) }
        while menu.items.last?.isSeparatorItem == true { menu.removeItem(at: menu.items.count - 1) }
    }

    @objc private func highlightFromMenu() { onHighlight?(nil) }
    @objc private func highlightWithColorFromMenu(_ sender: NSMenuItem) {
        if let color = sender.representedObject as? String { onHighlight?(HighlightColor(rawValue: color)) }
    }
    @objc private func removeHighlightFromMenu() { if let id = contextHighlightId { onRemoveHighlight?(id) } }
    @objc private func editNoteFromMenu() { if let id = contextHighlightId { onEditNote?(id) } }
    @objc private func colorFromMenu(_ sender: NSMenuItem) {
        guard let id = contextHighlightId, let raw = sender.representedObject as? String,
              let color = HighlightColor(rawValue: raw) else { return }
        onSetHighlightColor?(id, color)
    }
    @objc private func copyCitationFromMenu() { onCopyCitation?() }
    @objc private func searchFromMenu() { onSearch?(contextText) }

    /// The system Look Up gesture (three-finger tap). WebKit doesn't act on it in an
    /// app's web view, so look the word up ourselves.
    override func quickLook(with event: NSEvent) {
        onLookUp?(convert(event.locationInWindow, from: nil))
    }

    private func menuItem(_ title: String, _ symbol: String, _ action: Selector) -> NSMenuItem {
        HighlightMenus.item(title, symbol, action, target: self)
    }
}

/// Context-menu pieces the web and PDF readers share.
enum HighlightMenus {
    static func item(_ title: String, _ symbol: String?, _ action: Selector, target: AnyObject) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = target
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        return item
    }

    /// A submenu of highlight colors, each with its swatch, the current one checked.
    static func colorMenu(selected: HighlightColor, target: AnyObject, action: Selector, title: String = "Color") -> NSMenuItem {
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        parent.image = NSImage(systemSymbolName: "paintpalette", accessibilityDescription: nil)
        let submenu = NSMenu(title: title)
        for color in HighlightColor.allCases {
            let item = NSMenuItem(title: color.label, action: action, keyEquivalent: "")
            item.target = target
            item.representedObject = color.rawValue
            item.state = color == selected ? .on : .off
            item.image = swatch(color)
            submenu.addItem(item)
        }
        parent.submenu = submenu
        return parent
    }

    static func swatch(_ color: HighlightColor) -> NSImage {
        NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            if color == .underline {
                color.nsColor.setFill()
                NSBezierPath(roundedRect: NSRect(x: 1, y: 1, width: 10, height: 2.2), xRadius: 1, yRadius: 1).fill()
            } else {
                color.nsColor.withAlphaComponent(0.75).setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            }
            return true
        }
    }
}

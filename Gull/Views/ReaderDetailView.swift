import AppKit
import PDFKit
import SwiftUI
import WebKit

/// The reading area: the book surface, the chapter scrollbar beside it, and
/// the footnote popover floating over it.
struct ReaderDetailView: View {
    @Bindable var model: ReaderModel
    @Bindable private var settings = ReaderSettings.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var toolbarHeight: CGFloat = 0

    private struct SettingsKey: Equatable {
        var style: ReadingStyle
        var chapterScrollbar: Bool
        var zoom: PDFZoom
    }

    private var theme: ReaderTheme { settings.theme(dark: colorScheme == .dark) }

    private var settingsKey: SettingsKey {
        SettingsKey(style: model.readingStyle(theme: theme), chapterScrollbar: settings.chapterScrollbar, zoom: settings.pdfZoom)
    }

    private var showsScrollbar: Bool {
        settings.chapterScrollbar && model.hasBook && !model.scrollMap.segments.isEmpty
    }

    /// The width the chapter scrollbar takes at the trailing edge (bar, plus padding either side).
    private static let scrollbarWidth: CGFloat = 18

    var body: some View {
        surface
            // Measured here, outside the book's `ignoresSafeArea`, where the toolbar still
            // shows up as a safe-area inset (inside it, the inset reads as zero).
            .onGeometryChange(for: CGFloat.self, of: { $0.safeAreaInsets.top }) { toolbarHeight = $0 }
            // Inside the safe area: with `obscuredContentInsets`, WebKit's client
            // coordinates start below the toolbar too.
            .overlay { FootnoteOverlay(model: model) }
            .overlay { NoteEditorOverlay(model: model) }
            .overlay(alignment: .bottom) {
                if model.showsNavigationHint && model.hasBook {
                    NavigationHint(model: model)
                        .padding(.bottom, 18)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .animation(.easeOut(duration: 0.2), value: model.showsNavigationHint)
            .overlay(alignment: .topTrailing) {
                if model.hasBook && !model.visibleBookmarks.isEmpty {
                    BookmarkRibbon { model.toggleBookmark() }
                        .padding(.trailing, showsScrollbar ? 26 : 14)
                }
            }
            // Over the book rather than beside it, so the book (and the toolbar's blur
            // of it) spans the full width. A PDF reserves the strip as an inset; a page
            // already has the room in its side padding.
            .overlay(alignment: .trailing) {
                if showsScrollbar {
                    ChapterScrollbar(map: model.scrollMap, onJumpStart: { model.scrollbarJumpBegan() }) {
                        model.scrollTo(offset: $0)
                    }
                        .padding(.vertical, 12)
                        .padding(.trailing, 8)
                }
            }
        .background(Color(hex: theme.background))
        .onChange(of: settingsKey, initial: true) { model.applySettings(settings, theme: theme) }
    }

    @ViewBuilder private var surface: some View {
        switch model.phase {
        case .empty:
            Placeholder {
                Message(title: "No Book Open", systemImage: "book.closed",
                        description: model.isStandalone
                            ? "This book is no longer available."
                            : "Choose a book from the sidebar, or open one with ⌘O.")
            }
        case .loading:
            Placeholder { ProgressView().controlSize(.small) }
        case .reflowable:
            // The page runs under the toolbar, which blurs it like a scroll pocket;
            // WebKit is told how much is covered so the text starts below it.
            HostedNSView(view: model.web.webView)
                .ignoresSafeArea(.container, edges: .top)
                .onChange(of: toolbarHeight, initial: true) { _, top in model.web.setTopInset(top) }
        case .pdf:
            HostedNSView(view: model.pdf.pdfView)
                .ignoresSafeArea(.container, edges: .top)
                .onChange(of: coveredInsets, initial: true) { _, insets in
                    model.pdf.setInsets(top: insets.top, trailing: insets.trailing)
                }
        case .failed(let message):
            Placeholder {
                Message(title: "Couldn’t Open Book", systemImage: "exclamationmark.triangle", description: message)
            }
        }
    }

    /// What covers a PDF: the toolbar above, the chapter scrollbar at the trailing edge.
    /// The strip is reserved whenever the scrollbar is turned on, not only once its
    /// chapters are known, so the page doesn't shift when they arrive.
    private var coveredInsets: EdgeInsets {
        EdgeInsets(top: toolbarHeight, leading: 0, bottom: 0,
                   trailing: settings.chapterScrollbar ? Self.scrollbarWidth : 0)
    }
}

/// What fills the reader instead of a book. Over plain content the toolbar
/// draws a separator line, so it sits in a scroll view whose top edge effect
/// is hidden.
private struct Placeholder<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        // Sized from the proxy: `containerRelativeFrame` left the scroll view
        // at a default 500pt wide, with its own edge line above it.
        GeometryReader { proxy in
            ScrollView {
                content.frame(width: proxy.size.width, height: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollEdgeEffectHidden(true, for: .top)
        }
    }
}

/// Laid out like `ContentUnavailableView`, which scrolls internally and so
/// brings its own edge line back.
private struct Message: View {
    let title: String
    let systemImage: String
    let description: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.system(size: 40))
                .padding(.bottom, 10)
            Text(title).font(.title3.bold())
            Text(description)
        }
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: 440)
    }
}

/// Hosts an AppKit view the reader controllers own and keep across renders.
struct HostedNSView: NSViewRepresentable {
    let view: NSView

    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

// MARK: - Footnote popover

private struct FootnoteOverlay: View {
    @Bindable var model: ReaderModel

    var body: some View {
        GeometryReader { _ in
            if let footnote = model.footnote {
                // The popover goes on the note-sized anchor, before `.position`:
                // after it, the anchor is the whole overlay.
                Color.clear
                    .frame(width: max(footnote.rect.width, 1), height: max(footnote.rect.height, 1))
                    .popover(isPresented: Binding(
                        get: { model.footnote?.id == footnote.id },
                        set: { if !$0 { model.footnote = nil } }
                    ), arrowEdge: .top) {
                        ScrollView {
                            Text(footnote.text)
                                .font(.system(size: 13))
                                .lineSpacing(3)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(16)
                        }
                        .frame(width: 360)
                        .frame(maxHeight: 320)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .position(x: footnote.rect.midX, y: footnote.rect.midY)
            }
        }
        .allowsHitTesting(model.footnote != nil)
    }
}

// MARK: - Notes

/// The note editor, a popover on the highlight being annotated.
private struct NoteEditorOverlay: View {
    @Bindable var model: ReaderModel

    var body: some View {
        GeometryReader { _ in
            if let editor = model.noteEditor {
                Color.clear
                    .frame(width: max(editor.rect.width, 1), height: max(editor.rect.height, 1))
                    .popover(isPresented: Binding(
                        get: { model.noteEditor?.id == editor.id },
                        set: { if !$0, model.noteEditor?.id == editor.id { model.noteEditor = nil } }
                    ), arrowEdge: .bottom) {
                        NoteEditor(model: model, highlightId: editor.highlightId)
                    }
                    .position(x: editor.rect.midX, y: editor.rect.midY)
            }
        }
        .allowsHitTesting(model.noteEditor != nil)
    }
}

/// Edits one highlight's note. It saves as it closes, and the note stays empty
/// (no marker in the page) if nothing was written.
private struct NoteEditor: View {
    let model: ReaderModel
    let highlightId: String
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        let highlight = model.highlight(highlightId)
        VStack(alignment: .leading, spacing: 10) {
            if let highlight {
                HStack(alignment: .top, spacing: 8) {
                    HighlightBar(color: highlight.style)
                    Text(highlight.text)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            TextEditor(text: $text)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .focused($focused)
                .frame(minHeight: 90, maxHeight: 220)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("Add a note")
                            .font(.system(size: 13))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .allowsHitTesting(false)
                    }
                }
            HStack {
                Text("⌘↩ to save").font(.caption).foregroundStyle(.tertiary)
                Spacer()
                Button("Done") { model.noteEditor = nil }
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(14)
        .frame(width: 320)
        .onAppear {
            text = highlight?.note ?? ""
            focused = true
        }
        .onDisappear { model.setHighlightNote(highlightId, text) }
    }
}

/// The colored stripe beside a highlight's text in lists and popovers.
struct HighlightBar: View {
    let color: HighlightColor

    var body: some View {
        RoundedRectangle(cornerRadius: 1.5)
            .fill(Color(nsColor: color.nsColor).opacity(color == .underline ? 0.9 : 0.75))
            .frame(width: 3)
    }
}

// MARK: - Back / Forward

/// The capsule that appears after a jump, offering the way back (⌘[) and forward (⌘]).
private struct NavigationHint: View {
    @Bindable var model: ReaderModel

    var body: some View {
        HStack(spacing: 2) {
            Button { model.goBack() } label: {
                Label("Back", systemImage: "chevron.backward")
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .contentShape(Capsule())
            }
            .disabled(!model.canGoBack)
            .help("Go Back (⌘[)")
            Divider().frame(height: 14)
            Button { model.goForward() } label: {
                Label("Forward", systemImage: "chevron.forward")
                    .labelStyle(TrailingIconLabelStyle())
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .contentShape(Capsule())
            }
            .disabled(!model.canGoForward)
            .help("Go Forward (⌘])")
        }
        .buttonStyle(.plain)
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 4)
        .glassEffect(.regular, in: .capsule)
        .onHover { model.navigationHintHovered($0) }
    }
}

private struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.title
            configuration.icon
        }
    }
}

// MARK: - Bookmarks

/// A ribbon in the corner while a bookmarked place is on screen; clicking it removes the bookmark.
private struct BookmarkRibbon: View {
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: hovered ? "bookmark.slash.fill" : "bookmark.fill")
                .font(.system(size: 16))
                .foregroundStyle(Color.accentColor)
                .frame(width: 24, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help("Remove Bookmark (⌘B)")
        .accessibilityLabel("Remove bookmark")
    }
}

// MARK: - Chapter scrollbar

/// The segmented scrollbar that maps the whole book: one segment per TOC
/// entry, sized by how much text it spans and filled as it is read. Click or
/// drag to jump; hover to see the chapter name.
struct ChapterScrollbar: View {
    let map: ScrollMap
    var onJumpStart: () -> Void = {}
    let onJump: (Double) -> Void

    @State private var hover: (title: String, y: CGFloat)?
    @State private var dragging = false

    private struct Bar {
        var y: CGFloat
        var height: CGFloat
        var fill: CGFloat
        var top: Double
        var span: Double
        var title: String
    }

    private static let minSegment: CGFloat = 2

    private func layout(height: CGFloat) -> [Bar] {
        let count = map.segments.count
        guard count > 0, map.total > 0 else { return [] }
        var gap: CGFloat = 3
        if CGFloat(count) * 6 + CGFloat(count) * gap > height { gap = 1 }
        if CGFloat(count) * 3 + CGFloat(count) * gap > height { gap = 0 }
        let available = max(1, height - CGFloat(count - 1) * gap)

        let spans: [Double] = map.segments.indices.map { index in
            let end = index + 1 < count ? map.segments[index + 1].top : map.total
            return max(1e-6, end - map.segments[index].top)
        }
        let total = spans.reduce(0, +)
        var heights = spans.map { CGFloat($0 / total) * available }
        var deficit: CGFloat = 0
        var flexible: CGFloat = 0
        for index in heights.indices {
            if heights[index] < Self.minSegment {
                deficit += Self.minSegment - heights[index]
                heights[index] = Self.minSegment
            } else {
                flexible += heights[index]
            }
        }
        if deficit > 0, flexible > 0 {
            let scale = max(0, (flexible - deficit) / flexible)
            for index in heights.indices where heights[index] > Self.minSegment { heights[index] *= scale }
        }

        let viewportEnd = map.viewportTop + map.viewportHeight
        var y: CGFloat = 0
        return map.segments.indices.map { index in
            let segment = map.segments[index]
            let span = spans[index]
            var ratio = 0.0
            if viewportEnd >= segment.top + span { ratio = 1 } else if viewportEnd > segment.top { ratio = (viewportEnd - segment.top) / span }
            let bar = Bar(y: y, height: heights[index], fill: CGFloat(max(0, min(1, ratio))) * heights[index],
                          top: segment.top, span: span, title: segment.title)
            y += heights[index] + gap
            return bar
        }
    }

    private func bar(at y: CGFloat, in bars: [Bar]) -> Bar? {
        bars.first { y >= $0.y && y < $0.y + $0.height + 3 } ?? (y < 0 ? bars.first : bars.last)
    }

    var body: some View {
        GeometryReader { proxy in
            let bars = layout(height: proxy.size.height)
            Canvas { context, size in
                let track = Color.primary.opacity(0.13)
                for bar in bars {
                    let rect = CGRect(x: 0, y: bar.y, width: size.width, height: bar.height)
                    context.fill(Path(roundedRect: rect, cornerRadius: min(2, bar.height / 2)), with: .color(track))
                    if bar.fill > 0 {
                        let fill = CGRect(x: 0, y: bar.y, width: size.width, height: bar.fill)
                        context.fill(Path(roundedRect: fill, cornerRadius: min(2, bar.height / 2)), with: .color(.accentColor))
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                guard let target = bar(at: value.location.y, in: bars) else { return }
                if !dragging {
                    dragging = true
                    onJumpStart()
                }
                let within = max(0, min(1, Double((value.location.y - target.y) / max(target.height, 1))))
                onJump(target.top + target.span * within)
            }.onEnded { _ in dragging = false })
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    if let target = bar(at: location.y, in: bars), !target.title.isEmpty {
                        hover = (target.title, location.y)
                    } else {
                        hover = nil
                    }
                case .ended:
                    hover = nil
                }
            }
            .overlay(alignment: .topTrailing) {
                if let hover {
                    Text(hover.title)
                        .font(.system(size: 12))
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .glassEffect(.regular, in: .rect(cornerRadius: 6))
                        .fixedSize()
                        .offset(x: -16, y: hover.y - 12)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(width: 8)
        .accessibilityElement()
        .accessibilityLabel("Chapter scrollbar")
        .accessibilityValue(Text("\(Int(min(1, (map.viewportTop + map.viewportHeight) / max(map.total, 1)) * 100)) percent"))
    }
}

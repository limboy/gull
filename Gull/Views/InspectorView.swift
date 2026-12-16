import SwiftUI

/// One toolbar popover: table of contents, highlights, or search.
struct InspectorView: View {
    @Bindable var model: ReaderModel
    let mode: InspectorMode

    var body: some View {
        VStack(spacing: 0) {
            switch mode {
            case .toc: TocPanel(model: model)
            case .highlights: HighlightsPanel(model: model)
            case .bookmarks: BookmarksPanel(model: model)
            case .search: SearchPanel(model: model)
            }
        }
        .padding(.top, 8)
        .frame(width: 320, height: 460, alignment: .top)
    }
}

/// A gentle placeholder for empty panels.
private struct PanelMessage: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
            .padding(.top, 40)
        Spacer(minLength: 0)
    }
}

// MARK: - Contents

private struct TocPanel: View {
    @Bindable var model: ReaderModel
    @State private var isHovering = false

    var body: some View {
        if !model.hasBook {
            PanelMessage(text: "Open a book to see its contents.")
        } else if model.toc.isEmpty {
            PanelMessage(text: "This book has no table of contents.")
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(model.toc) { item in
                            TocRow(item: item, isActive: item.id == model.activeTocIndex) {
                                model.goToToc(item)
                                model.openPanel = nil
                            }
                                .id(item.id)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 16)
                }
                .scrollIndicators(.automatic)
                .onHover { isHovering = $0 }
                .onChange(of: model.activeTocIndex, initial: true) { _, active in
                    // Follow the reader, but never yank the list from under the pointer.
                    guard let active, !isHovering else { return }
                    proxy.scrollTo(active, anchor: .center)
                }
            }
        }
    }
}

private struct TocRow: View {
    let item: FlatTocItem
    let isActive: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(item.title)
                .font(.system(size: 13, weight: isActive ? .medium : .regular))
                .foregroundStyle(isActive || item.level == 1 ? .primary : .secondary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, CGFloat(item.level - 1) * 14 + 8)
                .padding(.trailing, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isActive ? Color(nsColor: .unemphasizedSelectedContentBackgroundColor)
                              : hovered ? Color.primary.opacity(0.06) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

// MARK: - Highlights

private struct HighlightsPanel: View {
    @Bindable var model: ReaderModel

    var body: some View {
        let groups = model.highlightGroups
        if !model.hasBook {
            PanelMessage(text: "Open a book to see highlights.")
        } else if groups.isEmpty {
            PanelMessage(text: "No highlights yet. Select text to highlight it.")
        } else {
            VStack(spacing: 0) {
                HStack {
                    let count = groups.reduce(0) { $0 + $1.highlights.count }
                    Text(count == 1 ? "1 highlight" : "\(count) highlights")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Menu {
                        Button("Export as Markdown…") {
                            let window = NSApp.mainWindow
                            model.openPanel = nil
                            model.exportHighlights(window: window)
                        }
                        Button("Copy as Markdown") { model.copyHighlightsMarkdown() }
                    } label: {
                        Label("Export", systemImage: "square.and.arrow.up")
                            .labelStyle(.titleAndIcon)
                            .font(.caption)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Export highlights and notes as Markdown")
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 4)

                List {
                    ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                        Section {
                            ForEach(group.highlights) { highlight in
                                HighlightRow(model: model, highlight: highlight)
                            }
                        } header: {
                            Text(group.title.isEmpty ? "Highlights" : group.title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
            }
        }
    }
}

private struct HighlightRow: View {
    let model: ReaderModel
    let highlight: Highlight
    @State private var hovered = false
    @State private var editingNote = false
    @State private var draft = ""
    @FocusState private var noteFocused: Bool

    private func open() {
        model.openHighlight(highlight)
        model.openPanel = nil
    }

    private func delete() { model.removeHighlight(highlight.id) }

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                HighlightBar(color: highlight.style)
                VStack(alignment: .leading, spacing: 4) {
                    Button(action: open) {
                        Text(highlight.text)
                            .font(.system(size: 13))
                            .underline(highlight.style == .underline, color: Color(nsColor: highlight.style.nsColor))
                            .lineLimit(4)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if editingNote {
                        TextField("Add a note", text: $draft, axis: .vertical)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            .lineLimit(1...8)
                            .focused($noteFocused)
                            .padding(6)
                            .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06)))
                            .onSubmit(commitNote)
                            .onKeyPress(.escape) {
                                editingNote = false
                                return .handled
                            }
                            .onChange(of: noteFocused) { _, focused in if !focused { commitNote() } }
                    } else if highlight.hasNote, let note = highlight.note {
                        Text(note)
                            .font(.system(size: 12))
                            .foregroundStyle(.primary.opacity(0.85))
                            .lineLimit(6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, 6)
                            .overlay(alignment: .leading) {
                                Rectangle().fill(Color.secondary.opacity(0.35)).frame(width: 1)
                            }
                            .onTapGesture(count: 2, perform: startEditing)
                    }

                    Text(Date(timeIntervalSince1970: highlight.createdAt / 1000), format: .dateTime.month().day().year().hour().minute())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            VStack(spacing: 6) {
                Button(action: startEditing) {
                    Image(systemName: highlight.hasNote ? "note.text" : "note.text.badge.plus")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .help(highlight.hasNote ? "Edit Note" : "Add Note")
                .accessibilityLabel(highlight.hasNote ? "Edit note" : "Add note")
                Button(action: delete) {
                    Image(systemName: "trash")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .help("Delete Highlight")
                .accessibilityLabel("Delete highlight")
            }
            .buttonStyle(.borderless)
            .opacity(hovered || editingNote ? 1 : 0)
        }
        .padding(.vertical, 4)
        .onHover { hovered = $0 }
        .contextMenu {
            Button("Go to Highlight", action: open)
            Button(highlight.hasNote ? "Edit Note" : "Add Note", action: startEditing)
            Picker("Color", selection: Binding(
                get: { highlight.style },
                set: { model.setHighlightColor(highlight.id, $0) }
            )) {
                ForEach(HighlightColor.allCases) { color in
                    Label { Text(color.label) } icon: { Image(nsImage: HighlightMenus.swatch(color)) }
                        .tag(color)
                }
            }
            Divider()
            Button("Copy Text") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(highlight.text, forType: .string)
            }
            Button("Copy with Citation") { model.copyWithCitation(highlight) }
            Divider()
            Button("Delete Highlight", role: .destructive, action: delete)
        }
    }

    private func startEditing() {
        draft = highlight.note ?? ""
        editingNote = true
        DispatchQueue.main.async { noteFocused = true }
    }

    private func commitNote() {
        guard editingNote else { return }
        editingNote = false
        if draft != (highlight.note ?? "") { model.setHighlightNote(highlight.id, draft) }
    }
}

// MARK: - Bookmarks

private struct BookmarksPanel: View {
    @Bindable var model: ReaderModel

    var body: some View {
        let bookmarks = model.bookmarks
        if !model.hasBook {
            PanelMessage(text: "Open a book to see bookmarks.")
        } else {
            VStack(spacing: 0) {
                HStack {
                    Text(bookmarks.count == 1 ? "1 bookmark" : "\(bookmarks.count) bookmarks")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    let marked = !model.visibleBookmarks.isEmpty
                    Button {
                        model.toggleBookmark()
                    } label: {
                        Label(marked ? "Remove Bookmark" : "Bookmark This Page",
                              systemImage: marked ? "bookmark.slash" : "bookmark")
                            .labelStyle(.titleAndIcon)
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .help(marked ? "Remove the bookmark on this page (⌘B)" : "Bookmark this page (⌘B)")
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 4)

                if bookmarks.isEmpty {
                    PanelMessage(text: "No bookmarks yet. Press ⌘B to bookmark the page you’re on.")
                } else {
                    List(bookmarks) { bookmark in
                        BookmarkRow(bookmark: bookmark,
                                    open: {
                                        model.openBookmark(bookmark)
                                        model.openPanel = nil
                                    },
                                    delete: { model.removeBookmark(bookmark) })
                    }
                    .listStyle(.inset)
                    .scrollContentBackground(.hidden)
                }
            }
        }
    }
}

private struct BookmarkRow: View {
    let bookmark: Bookmark
    let open: () -> Void
    let delete: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Button(action: open) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "bookmark.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.accentColor)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 3) {
                        if !bookmark.chapterTitle.isEmpty {
                            Text(bookmark.chapterTitle)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Text(bookmark.snippet.isEmpty ? "Bookmark" : bookmark.snippet)
                            .font(.system(size: 13))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(Date(timeIntervalSince1970: bookmark.createdAt / 1000), format: .dateTime.month().day().year().hour().minute())
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: delete) {
                Image(systemName: "trash")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .opacity(hovered ? 1 : 0)
            .help("Delete Bookmark")
            .accessibilityLabel("Delete bookmark")
        }
        .padding(.vertical, 4)
        .onHover { hovered = $0 }
        .contextMenu {
            Button("Go to Bookmark", action: open)
            Divider()
            Button("Delete Bookmark", role: .destructive, action: delete)
        }
    }
}

// MARK: - Search

private struct SearchPanel: View {
    @Bindable var model: ReaderModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search in Book", text: $model.searchQuery)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit { if let first = model.searchResults.first { model.openSearchResult(first) } }
                    .onKeyPress(.escape) {
                        model.searchQuery = ""
                        return .handled
                    }
                if !model.searchQuery.isEmpty {
                    Button {
                        model.searchQuery = ""
                        focused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            if let status = model.searchStatus {
                PanelMessage(text: status)
            } else {
                let terms = SearchIndex.terms(for: model.searchQuery)
                List(model.searchResults) { result in
                    Button { model.openSearchResult(result) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            if !result.title.isEmpty {
                                Text(result.title)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Text(Self.highlighted(result.snippet, terms: terms))
                                .font(.system(size: 13))
                                .lineLimit(3)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
            }
        }
        .onAppear { focused = true }
        .onChange(of: model.searchFocusRequest) { focused = true }
    }

    static func highlighted(_ snippet: String, terms: [String]) -> AttributedString {
        var attributed = AttributedString(snippet)
        let lower = snippet.lowercased()
        for term in terms where !term.isEmpty {
            var from = lower.startIndex
            while let range = lower.range(of: term, range: from..<lower.endIndex) {
                let start = lower.distance(from: lower.startIndex, to: range.lowerBound)
                let length = lower.distance(from: range.lowerBound, to: range.upperBound)
                let chars = attributed.characters
                if start + length <= chars.count {
                    let lowerBound = chars.index(chars.startIndex, offsetBy: start)
                    let upperBound = chars.index(lowerBound, offsetBy: length)
                    attributed[lowerBound..<upperBound].backgroundColor = Color.yellow.opacity(0.45)
                    attributed[lowerBound..<upperBound].font = .system(size: 13, weight: .semibold)
                }
                from = range.upperBound
            }
        }
        return attributed
    }
}

import AppKit
import SwiftUI

struct ZLibraryView: View {
    @Bindable private var store = ZLibraryStore.shared

    var body: some View {
        VStack(spacing: 0) {
            if store.isSignedIn {
                searchHeader
                Divider()
                resultsBody
                Divider()
                footerBar
            } else {
                signedOutView
            }
        }
        .frame(minWidth: 620, minHeight: 460)
        .sheet(item: $store.selectedBook) { book in
            ZLibraryBookDetailSheet(initialBook: book)
        }
    }

    private var signedOutView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Sign in to Z-Library")
                        .font(.title2.weight(.semibold))
                    Text("Use your email and password, or import a Netscape cookie file if API login or bot protection blocks direct sign-in.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ZLibraryAccountForm()
            }
            .padding(28)
            .frame(maxWidth: 460, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var searchHeader: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search books, authors, ISBN…", text: $store.query)
                        .textFieldStyle(.plain)
                        .onSubmit {
                            Task { await store.search(page: 1) }
                        }
                    if !store.query.isEmpty {
                        Button {
                            store.query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))

                Button("Search") {
                    Task { await store.search(page: 1) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.isSearching || store.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if let error = store.searchError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var resultsBody: some View {
        if store.isSearching && store.results.isEmpty {
            VStack(spacing: 10) {
                ProgressView()
                Text("Searching \(store.domain)…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !store.hasSearched {
            ContentUnavailableView(
                "Search Z-Library",
                systemImage: "books.vertical",
                description: Text("Books download directly into \(store.effectiveDownloadFolder.lastPathComponent).")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if store.results.isEmpty {
            ContentUnavailableView.search(text: store.query)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(store.results, id: \.uniqueID) { book in
                ZLibraryBookRow(book: book)
                    .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
            }
            .listStyle(.inset)
            .overlay {
                if store.isSearching {
                    ProgressView()
                        .padding(12)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    private var footerBar: some View {
        HStack(spacing: 12) {
            if let profile = store.profile, profile.quotaKnown {
                Text("Downloads today: \(profile.downloadsToday)/\(profile.downloadsLimit) (\(profile.remaining) left)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Text(store.domain)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if store.hasSearched && store.totalPages > 1 {
                HStack(spacing: 8) {
                    Button {
                        Task { await store.search(page: store.currentPage - 1) }
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .disabled(store.currentPage <= 1 || store.isSearching)

                    Text("Page \(store.currentPage) of \(store.totalPages)")
                        .font(.callout)
                        .monospacedDigit()

                    Button {
                        Task { await store.search(page: store.currentPage + 1) }
                    } label: {
                        Image(systemName: "chevron.right")
                    }
                    .disabled(store.currentPage >= store.totalPages || store.isSearching)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

private struct ZLibraryBookRow: View {
    let book: ZLibraryBook
    @Bindable private var store = ZLibraryStore.shared

    var body: some View {
        let displayBook = store.mergedBook(for: book)
        HStack(alignment: .center, spacing: 12) {
            Button {
                store.selectBook(book)
            } label: {
                HStack(alignment: .center, spacing: 12) {
                    ZLibraryCoverThumbnail(urlString: displayBook.coverURL)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(displayBook.title)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(2)

                        let metaParts = [displayBook.author, displayBook.year, displayBook.publisher]
                            .filter { !$0.isEmpty }
                        if !metaParts.isEmpty {
                            Text(metaParts.joined(separator: " · "))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        HStack(spacing: 8) {
                            if !displayBook.normalizedExtension.isEmpty {
                                Text(displayBook.normalizedExtension.uppercased())
                                    .font(.caption.weight(.medium))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(
                                        displayBook.isSupportedByGull ? Color.accentColor.opacity(0.15) : Color.orange.opacity(0.18),
                                        in: RoundedRectangle(cornerRadius: 4)
                                    )
                                    .foregroundStyle(displayBook.isSupportedByGull ? Color.accentColor : Color.orange)
                            }
                            if !displayBook.displaySize.isEmpty {
                                Text(displayBook.displaySize)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if !displayBook.language.isEmpty {
                                Text(displayBook.language)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if !displayBook.pages.isEmpty {
                                Text("\(displayBook.pages) pp.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if displayBook.displayRating != nil || displayBook.displayQuality != nil {
                                ZLibraryScoreBadge(rating: displayBook.displayRating, quality: displayBook.displayQuality)
                            }
                            if let count = store.bookComments[book.uniqueID]?.count, count > 0 {
                                Label("\(count)", systemImage: "bubble.left")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if !displayBook.isSupportedByGull && !displayBook.normalizedExtension.isEmpty {
                                Text("Unsupported by Gull")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        }

                        if case .failed(let message) = store.downloads[book.uniqueID] {
                            Text(message)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .lineLimit(2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)

            ZLibraryBookActionControls(book: displayBook)
        }
        .padding(.vertical, 2)
    }
}

private struct ZLibraryScoreBadge: View {
    let rating: String?
    let quality: String?

    var body: some View {
        HStack(spacing: 4) {
            if let rating {
                HStack(spacing: 2) {
                    Image(systemName: "star")
                        .foregroundStyle(.orange)
                    Text("\(rating) / 5")
                        .foregroundStyle(.orange)
                }
            }
            if let quality {
                Text("Q \(quality)")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption.monospacedDigit())
        .help(tooltipText)
    }

    private var tooltipText: String {
        var parts: [String] = []
        if let rating { parts.append("Interest score: \(rating)/5") }
        if let quality { parts.append("File quality: \(quality)/5") }
        return parts.joined(separator: " · ")
    }
}

private struct ZLibraryBookActionControls: View {
    let book: ZLibraryBook
    @Bindable private var store = ZLibraryStore.shared

    private static let controlHeight: CGFloat = 26

    var body: some View {
        switch store.downloads[book.uniqueID] {
        case .downloading(let received, let expected):
            ZLibraryDownloadProgressButton(
                progress: expected > 0 ? min(1.0, Double(received) / Double(expected)) : nil,
                size: Self.controlHeight
            ) {
                store.cancelDownload(book)
            }
        case .downloaded(let url):
            let supported = BookFormat.isSupported(url)
            HStack(spacing: 6) {
                Button {
                    LibraryStore.shared.activePath = url.path
                    AppDelegate.shared.showLibrary()
                } label: {
                    Text("Open")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .frame(height: Self.controlHeight)
                        .background(Color.accentColor.opacity(supported ? 1 : 0.45), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!supported)

                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 32, height: Self.controlHeight)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Show in Finder")
            }
        case .failed:
            Button {
                store.download(book)
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.orange)
                    .frame(width: Self.controlHeight, height: Self.controlHeight)
                    .background(Color.orange.opacity(0.14), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Retry download")
        case nil:
            Button {
                store.download(book)
            } label: {
                Image(systemName: "icloud.and.arrow.down")
                    .font(.system(size: 17, weight: .regular))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: Self.controlHeight + 4, height: Self.controlHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Download")
        }
    }
}

private struct ZLibraryDownloadProgressButton: View {
    let progress: Double?
    let size: CGFloat
    let cancel: () -> Void

    @State private var spinning = false

    var body: some View {
        Button(action: cancel) {
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.14), lineWidth: 2.5)

                if let progress {
                    Circle()
                        .trim(from: 0, to: max(0.04, progress))
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 0.15), value: progress)
                } else {
                    Circle()
                        .trim(from: 0, to: 0.28)
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(spinning ? 360 : 0))
                        .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: spinning)
                        .onAppear { spinning = true }
                        .onDisappear { spinning = false }
                }

                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.accentColor)
                    .frame(width: 8, height: 8)
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Cancel download")
        .accessibilityLabel("Cancel download")
    }
}

private struct ZLibraryBookDetailSheet: View {
    enum Tab: Hashable { case about, comments }

    let initialBook: ZLibraryBook
    @Bindable private var store = ZLibraryStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var selectedTab: Tab = .about

    private var book: ZLibraryBook { store.mergedBook(for: initialBook) }
    private var commentsResponse: ZLibraryCommentsResponse? { store.bookComments[initialBook.uniqueID] }
    private var isLoadingDetail: Bool { store.loadingDetails.contains(initialBook.uniqueID) }
    private var isLoadingComments: Bool { store.loadingComments.contains(initialBook.uniqueID) }

    var body: some View {
        VStack(spacing: 0) {
            detailHeader
            Divider()
            Picker("Section", selection: $selectedTab) {
                Text("About Book").tag(Tab.about)
                Text(commentsTabLabel).tag(Tab.comments)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 320)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            Divider()
            ScrollView {
                switch selectedTab {
                case .about:
                    aboutContent
                case .comments:
                    commentsContent
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 600, height: 540)
    }

    private var commentsTabLabel: String {
        if let count = commentsResponse?.count {
            return "Comments (\(count))"
        }
        return "Comments"
    }

    private var detailHeader: some View {
        HStack(alignment: .top, spacing: 16) {
            ZLibraryCoverThumbnail(urlString: book.coverURL, width: 78, height: 112)

            VStack(alignment: .leading, spacing: 5) {
                Text(book.title)
                    .font(.title3.weight(.semibold))
                    .textSelection(.enabled)
                    .lineLimit(3)

                if !book.author.isEmpty {
                    Text(book.author)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(2)
                }

                let pubYear = [book.publisher, book.year].filter { !$0.isEmpty }.joined(separator: " · ")
                if !pubYear.isEmpty {
                    Text(pubYear)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 8) {
                    if !book.normalizedExtension.isEmpty {
                        Text(book.normalizedExtension.uppercased())
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                book.isSupportedByGull ? Color.accentColor.opacity(0.15) : Color.orange.opacity(0.18),
                                in: RoundedRectangle(cornerRadius: 4)
                            )
                            .foregroundStyle(book.isSupportedByGull ? Color.accentColor : Color.orange)
                    }
                    if !book.displaySize.isEmpty {
                        Text(book.displaySize)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if !book.language.isEmpty {
                        Text(book.language)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if book.displayRating != nil || book.displayQuality != nil {
                        ZLibraryScoreBadge(rating: book.displayRating, quality: book.displayQuality)
                    }
                }
                .padding(.top, 2)

                HStack(spacing: 8) {
                    ZLibraryBookActionControls(book: book)
                    Spacer()
                    Button("Close") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
                .padding(.top, 4)
            }
        }
        .padding(20)
    }

    private var aboutContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            if isLoadingDetail && book.description.isEmpty && book.categories.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading book details…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            if let error = store.detailErrors[initialBook.uniqueID] {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
            }

            let cleanedDescription = ZLibraryHTMLText.htmlToPlainText(book.description)
            if !cleanedDescription.isEmpty {
                Text(cleanedDescription)
                    .font(.body)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !isLoadingDetail {
                Text("No description available.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            let rows = metadataRows
            if !rows.isEmpty {
                Divider()
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 6) {
                    ForEach(rows, id: \.0) { label, value in
                        GridRow {
                            Text(label)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .gridColumnAlignment(.trailing)
                            Text(value)
                                .font(.callout)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var metadataRows: [(String, String)] {
        var rows: [(String, String)] = []
        if !book.categories.isEmpty { rows.append(("Categories", book.categories.joined(separator: ", "))) }
        if !book.series.isEmpty { rows.append(("Series", book.series)) }
        if !book.volume.isEmpty { rows.append(("Volume", book.volume)) }
        if !book.edition.isEmpty { rows.append(("Edition", book.edition)) }
        if !book.pages.isEmpty { rows.append(("Pages", book.pages)) }
        if !book.publisher.isEmpty { rows.append(("Publisher", book.publisher)) }
        if !book.year.isEmpty { rows.append(("Year", book.year)) }
        if !book.language.isEmpty { rows.append(("Language", book.language)) }
        let idValue = book.isbn.isEmpty ? book.identifier : book.isbn
        if !idValue.isEmpty { rows.append(("ISBN", idValue)) }
        let fileParts = [book.normalizedExtension.uppercased(), book.displaySize].filter { !$0.isEmpty }
        if !fileParts.isEmpty { rows.append(("File", fileParts.joined(separator: ", "))) }
        if let rating = book.displayRating { rows.append(("Interest", "\(rating) / 5")) }
        if let quality = book.displayQuality { rows.append(("Quality", "\(quality) / 5")) }
        if !book.md5.isEmpty { rows.append(("MD5", book.md5)) }
        return rows
    }

    private var commentsContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            if isLoadingComments && commentsResponse == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading comments…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 24)
            } else if let error = store.commentsErrors[initialBook.uniqueID], commentsResponse == nil {
                VStack(spacing: 8) {
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(.orange)
                    Button("Retry") {
                        Task { await store.loadBookMetadata(for: initialBook, force: true) }
                    }
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 24)
            } else if let response = commentsResponse {
                if response.commentsDisabled {
                    Text("Comments are disabled for this book.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 24)
                } else if response.comments.isEmpty {
                    Text("No comments yet.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 24)
                } else {
                    ForEach(response.threads) { thread in
                        ZLibraryCommentCard(thread: thread)
                    }
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ZLibraryCommentCard: View {
    let thread: ZLibraryCommentThread

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if thread.missingParent {
                Text("Re: Comment has been deleted")
                    .font(.caption.italic())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
            }

            commentRow(thread.comment)

            if !thread.replies.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(thread.replies) { reply in
                        commentRow(reply)
                    }
                }
                .padding(.leading, 28)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(.separator)
                        .frame(width: 2)
                        .padding(.leading, 12)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 8))
    }

    private func commentRow(_ comment: ZLibraryComment) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                ZLibraryAvatarThumbnail(urlString: comment.userAvatar)
                Text(comment.userName)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                if !comment.displayDate.isEmpty {
                    Text(comment.displayDate)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            Text(comment.text)
                .font(.callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ZLibraryAvatarThumbnail: View {
    let urlString: String
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "person.crop.circle.fill")
                    .resizable()
                    .foregroundStyle(.secondary.opacity(0.6))
            }
        }
        .frame(width: 22, height: 22)
        .clipShape(Circle())
        .task(id: urlString) {
            image = await ZLibraryCoverLoader.load(urlString)
        }
    }
}

private struct ZLibraryCoverThumbnail: View {
    let urlString: String
    var width: CGFloat = 40
    var height: CGFloat = 56
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: width, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
            } else {
                RoundedRectangle(cornerRadius: 4)
                    .fill(.quaternary.opacity(0.6))
                    .frame(width: width, height: height)
                    .overlay {
                        Image(systemName: "book.closed")
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .task(id: urlString) {
            image = await ZLibraryCoverLoader.load(urlString)
        }
    }
}

/// Fetches remote cover images with a 2 MiB size cap and blocks loopback/local hosts.
private enum ZLibraryCoverLoader {
    private static let maxBytes = 2 * 1024 * 1024

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        return URLSession(configuration: config)
    }()

    static func load(_ rawURL: String) async -> NSImage? {
        guard let url = URL(string: rawURL),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased(),
              !isLocalHost(host)
        else { return nil }

        var request = URLRequest(url: url)
        request.setValue(ZLibraryConstants.userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              data.count <= maxBytes
        else { return nil }
        return await Task.detached { NSImage(data: data) }.value
    }

    private static func isLocalHost(_ host: String) -> Bool {
        if host == "localhost" || host == "::1" || host.hasSuffix(".local") { return true }
        if host.hasPrefix("127.") || host.hasPrefix("10.") || host.hasPrefix("192.168.") { return true }
        return false
    }
}

// MARK: - Settings & login form

struct ZLibrarySettingsView: View {
    @Bindable private var store = ZLibraryStore.shared
    @State private var domainInput = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Account").font(.headline)
                ZLibraryAccountForm()
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                Text("Server domain").font(.headline)
                HStack(spacing: 8) {
                    TextField("https://z-lib.gd", text: $domainInput)
                        .textFieldStyle(.roundedBorder)
                        .onAppear { domainInput = store.domain }
                    Button("Verify & Use") {
                        Task { await store.verifyAndSetDomain(domainInput) }
                    }
                    .disabled(store.isCheckingMirror || domainInput.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                HStack(spacing: 8) {
                    Picker("Presets", selection: $domainInput) {
                        ForEach(store.allKnownDomains, id: \.self) { value in
                            Text(value).tag(value)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .onChange(of: domainInput) { _, newValue in
                        if store.allKnownDomains.contains(newValue) {
                            store.switchDomain(newValue)
                        }
                    }

                    if store.isCheckingMirror {
                        ProgressView().controlSize(.small)
                    } else if let status = store.mirrorStatus {
                        Text("\(status.status.rawValue): \(status.detail)")
                            .font(.caption)
                            .foregroundStyle(status.status == .healthy ? .green : .orange)
                            .lineLimit(2)
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                Text("Download folder").font(.headline)
                HStack(spacing: 8) {
                    Text(store.effectiveDownloadFolder.path)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Choose…") {
                        store.chooseDownloadFolder(window: NSApp.keyWindow)
                    }
                }
                Text("Downloaded books are saved here and automatically added to the library sidebar.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(24)
        .frame(width: 480)
        .onChange(of: store.domain) { _, newValue in
            domainInput = newValue
        }
    }
}

struct ZLibraryAccountForm: View {
    @Bindable private var store = ZLibraryStore.shared
    @State private var email = ""
    @State private var password = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if store.isSignedIn {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.profile?.email.isEmpty == false ? store.profile!.email : "Signed in (ID: \(store.session?.userID ?? ""))")
                            .font(.callout.weight(.medium))
                        if let profile = store.profile, profile.quotaKnown {
                            Text("Today: \(profile.downloadsToday)/\(profile.downloadsLimit) downloads")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Session saved locally for \(store.domain)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("Import cookies…") {
                        store.importCookiesFromPanel(window: NSApp.keyWindow)
                    }
                    Button("Sign out") {
                        store.signOut()
                    }
                }
            } else {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
                    GridRow {
                        Text("Email:").gridColumnAlignment(.trailing)
                        TextField("", text: $email, prompt: Text(verbatim: "you@example.com").foregroundStyle(.secondary))
                            .textFieldStyle(.roundedBorder)
                    }
                    GridRow {
                        Text("Password:")
                        SecureField("", text: $password, prompt: Text(verbatim: "Password").foregroundStyle(.secondary))
                            .textFieldStyle(.roundedBorder)
                            .onSubmit {
                                Task { await store.signIn(email: email, password: password) }
                            }
                    }
                }
                HStack(spacing: 8) {
                    Button("Sign in") {
                        Task { await store.signIn(email: email, password: password) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(store.isAuthenticating || email.isEmpty || password.isEmpty)

                    Button("Import cookie file…") {
                        store.importCookiesFromPanel(window: NSApp.keyWindow)
                    }
                    .disabled(store.isAuthenticating)

                    if store.isAuthenticating {
                        ProgressView().controlSize(.small)
                    }
                }
                Text("Credentials and session cookies are stored in ~/Library/Application Support/me.limboy.gull/zlibrary-session.json (0600).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let error = store.authError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        }
        .onAppear {
            if email.isEmpty { email = store.savedEmail }
            if password.isEmpty { password = store.savedPassword }
        }
        .onChange(of: store.isSignedIn) { _, signedIn in
            if !signedIn {
                email = store.savedEmail
                password = store.savedPassword
            }
        }
    }
}

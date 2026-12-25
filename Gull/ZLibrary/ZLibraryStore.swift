import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

/// App-wide Z-Library state: Keychain-backed session, domain configuration,
/// search results, quota, and per-book download tracking.
@Observable
final class ZLibraryStore {
    static let shared = ZLibraryStore()

    enum DownloadState: Equatable {
        case downloading(received: Int64, expected: Int64)
        case downloaded(URL)
        case failed(String)
    }

    private static let domainDefaultsKey = "zlibrary.domain"
    private static let customMirrorsDefaultsKey = "zlibrary.customMirrors"
    private static let downloadFolderDefaultsKey = "zlibrary.downloadFolder"

    private(set) var session: ZLibrarySession?
    private(set) var savedEmail = ""
    private(set) var savedPassword = ""
    private(set) var profile: ZLibraryProfile?
    private(set) var customMirrors: [String] = []
    private(set) var mirrorStatus: ZLibraryMirrorStatus?
    private(set) var isCheckingMirror = false

    var domain: String {
        didSet {
            let normalized = ZLibraryDomainPolicy.normalizeDomain(domain)
            UserDefaults.standard.set(normalized, forKey: Self.domainDefaultsKey)
        }
    }

    var downloadFolderPath: String {
        didSet {
            UserDefaults.standard.set(downloadFolderPath, forKey: Self.downloadFolderDefaultsKey)
        }
    }

    // Auth UI state
    private(set) var isAuthenticating = false
    var authError: String?

    // Search state
    var query = ""
    var extensionFilter = "supported" // "supported", "all", or specific extension
    var order: ZLibrarySearchOptions.Order = .bestmatch
    var exactMatch = false
    var fromYearText = ""
    var toYearText = ""
    var languageFilter = ""

    private(set) var results: [ZLibraryBook] = []
    private(set) var currentPage = 1
    private(set) var totalPages = 1
    private(set) var isSearching = false
    private(set) var hasSearched = false
    var searchError: String?

    // Book details & comments
    var selectedBook: ZLibraryBook?
    private(set) var bookDetails: [String: ZLibraryBook] = [:]
    private(set) var bookComments: [String: ZLibraryCommentsResponse] = [:]
    private(set) var loadingDetails: Set<String> = []
    private(set) var loadingComments: Set<String> = []
    private(set) var detailErrors: [String: String] = [:]
    private(set) var commentsErrors: [String: String] = [:]

    // Downloads
    private(set) var downloads: [String: DownloadState] = [:]
    @ObservationIgnored private var downloadTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let client = ZLibraryClient()

    var isSignedIn: Bool { session?.isValid == true }

    var allKnownDomains: [String] {
        var list = ZLibraryConstants.allowedDomainSuffixes.map { "https://\($0)" }
        for mirror in customMirrors where !list.contains(mirror) {
            list.append(mirror)
        }
        return list
    }

    var effectiveDownloadFolder: URL {
        if !downloadFolderPath.isEmpty {
            return URL(fileURLWithPath: downloadFolderPath, isDirectory: true)
        }
        if let first = LibraryStore.shared.folders.first?.path {
            return URL(fileURLWithPath: first, isDirectory: true)
        }
        let downloadsDir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        return downloadsDir.appendingPathComponent("Gull", isDirectory: true)
    }

    private init() {
        let savedDomain = UserDefaults.standard.string(forKey: Self.domainDefaultsKey)
        self.domain = (savedDomain?.isEmpty == false ? savedDomain! : ZLibraryConstants.defaultDomain)
        self.customMirrors = UserDefaults.standard.stringArray(forKey: Self.customMirrorsDefaultsKey) ?? []
        self.downloadFolderPath = UserDefaults.standard.string(forKey: Self.downloadFolderDefaultsKey) ?? ""

        if let stored = ZLibraryCredentialsStore.load() {
            self.savedEmail = stored.email
            self.savedPassword = stored.password
            if let loaded = stored.session, loaded.isValid {
                self.session = loaded
                self.domain = loaded.domain
                let client = self.client
                Task { await client.updateSession(loaded) }
            }
        }
    }

    // MARK: Auth

    func signIn(email: String, password: String) async {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEmail.isEmpty, !password.isEmpty else {
            authError = "Enter both email and password."
            return
        }
        guard let allowed = ZLibraryDomainPolicy.parseAllowedDomain(domain, customMirrors: customMirrors) else {
            authError = "Domain must be an allowlisted HTTPS origin or a verified custom mirror."
            return
        }
        isAuthenticating = true
        authError = nil
        defer { isAuthenticating = false }

        do {
            let newSession = try await client.login(
                domain: allowed.absoluteString,
                email: trimmedEmail,
                password: password
            )
            savedEmail = trimmedEmail
            savedPassword = password
            applySession(newSession)
            await refreshProfile()
        } catch {
            authError = error.localizedDescription
        }
    }

    func importCookiesFromPanel(window: NSWindow?) {
        let panel = NSOpenPanel()
        panel.title = "Import Netscape cookie file"
        panel.prompt = "Import"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.plainText, .data]
        let handler: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { await self?.importCookies(from: url) }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: handler) }
        else { handler(panel.runModal()) }
    }

    func importCookies(from url: URL) async {
        guard let allowed = ZLibraryDomainPolicy.parseAllowedDomain(domain, customMirrors: customMirrors) else {
            authError = "Domain must be an allowlisted HTTPS origin or a verified custom mirror."
            return
        }
        isAuthenticating = true
        authError = nil
        defer { isAuthenticating = false }

        do {
            let cookies = try ZLibraryCookieParser.parseNetscapeFile(at: url, targetDomain: allowed.absoluteString)
            let newSession = ZLibrarySession(domain: allowed.absoluteString, cookies: cookies)
            // Validate session right away by fetching profile; only keep if not expired.
            await client.updateSession(newSession)
            do {
                let fetchedProfile = try await client.fetchProfile()
                applySession(newSession)
                profile = fetchedProfile
            } catch ZLibraryError.sessionExpired {
                await client.updateSession(session)
                throw ZLibraryError.sessionExpired
            } catch ZLibraryError.botProtection(let host) {
                await client.updateSession(session)
                throw ZLibraryError.botProtection(host: host)
            } catch {
                // Keep imported session if profile endpoint itself had a transient/format error.
                applySession(newSession)
                authError = "Cookies imported, but profile check failed: \(error.localizedDescription)"
            }
        } catch {
            authError = error.localizedDescription
        }
    }

    func signOut() {
        for task in downloadTasks.values { task.cancel() }
        downloadTasks.removeAll()
        ZLibraryCredentialsStore.clear()
        savedEmail = ""
        savedPassword = ""
        session = nil
        profile = nil
        authError = nil
        results = []
        hasSearched = false
        searchError = nil
        downloads = [:]
        selectedBook = nil
        bookDetails = [:]
        bookComments = [:]
        loadingDetails = []
        loadingComments = []
        detailErrors = [:]
        commentsErrors = [:]
        let client = self.client
        Task { await client.updateSession(nil) }
    }

    func refreshProfile() async {
        guard isSignedIn else { return }
        do {
            profile = try await client.fetchProfile()
        } catch ZLibraryError.sessionExpired {
            handleSessionExpired()
        } catch {
            // Leave existing profile intact on transient failures.
        }
    }

    private func applySession(_ newSession: ZLibrarySession) {
        session = newSession
        domain = newSession.domain
        ZLibraryCredentialsStore.save(
            ZLibraryStoredCredentials(email: savedEmail, password: savedPassword, session: newSession)
        )
        let client = self.client
        Task { await client.updateSession(newSession) }
    }

    private func handleSessionExpired() {
        searchError = ZLibraryError.sessionExpired.localizedDescription
        authError = ZLibraryError.sessionExpired.localizedDescription
        profile = nil
    }

    // MARK: Domains / mirrors

    func switchDomain(_ rawDomain: String) {
        guard let allowed = ZLibraryDomainPolicy.parseAllowedDomain(rawDomain, customMirrors: customMirrors) else { return }
        let originString = ZLibraryDomainPolicy.normalizeDomain(allowed.absoluteString)
        domain = originString
        if var currentSession = session, currentSession.domain != originString {
            currentSession.domain = originString
            applySession(currentSession)
        }
    }

    func verifyAndSetDomain(_ rawDomain: String) async {
        let normalized = ZLibraryDomainPolicy.normalizeDomain(rawDomain)
        guard let origin = ZLibraryDomainPolicy.parseHTTPSOrigin(normalized) else {
            mirrorStatus = ZLibraryMirrorStatus(domain: rawDomain, status: .invalidDomain, detail: "Use an HTTPS origin like https://z-lib.gd.")
            return
        }
        isCheckingMirror = true
        let status = await client.probeMirror(origin.absoluteString)
        isCheckingMirror = false
        mirrorStatus = status

        guard status.status == .healthy else { return }
        let originString = ZLibraryDomainPolicy.normalizeDomain(origin.absoluteString)
        if !ZLibraryDomainPolicy.isAllowlistedHost(origin.host ?? ""), !customMirrors.contains(originString) {
            customMirrors.append(originString)
            UserDefaults.standard.set(customMirrors, forKey: Self.customMirrorsDefaultsKey)
        }
        domain = originString
        if var currentSession = session {
            currentSession.domain = originString
            applySession(currentSession)
        }
    }

    // MARK: Download folder

    func chooseDownloadFolder(window: NSWindow?) {
        let panel = NSOpenPanel()
        panel.title = "Choose download folder"
        panel.prompt = "Select folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        let handler: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.downloadFolderPath = url.standardizedFileURL.path
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: handler) }
        else { handler(panel.runModal()) }
    }

    // MARK: Search

    func search(page: Int = 1) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard isSignedIn else {
            searchError = ZLibraryError.notLoggedIn.localizedDescription
            return
        }

        let extensions: [String]
        switch extensionFilter {
        case "supported":
            extensions = Array(BookFormat.supportedExtensions).sorted()
        case "all":
            extensions = []
        default:
            extensions = [extensionFilter]
        }

        let languages = languageFilter
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }

        let options = ZLibrarySearchOptions(
            query: trimmed,
            page: max(1, page),
            limit: ZLibraryConstants.defaultSearchLimit,
            exact: exactMatch,
            fromYear: Int(fromYearText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0,
            toYear: Int(toYearText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0,
            languages: languages,
            extensions: extensions,
            order: order
        )

        isSearching = true
        searchError = nil
        defer { isSearching = false }

        do {
            let response = try await client.search(options)
            results = response.books
            currentPage = response.currentPage
            totalPages = response.totalPages
            hasSearched = true
        } catch ZLibraryError.sessionExpired {
            handleSessionExpired()
        } catch {
            searchError = error.localizedDescription
        }
    }

    // MARK: Book details & comments

    func mergedBook(for book: ZLibraryBook) -> ZLibraryBook {
        bookDetails[book.uniqueID] ?? book
    }

    func selectBook(_ book: ZLibraryBook) {
        selectedBook = book
        Task { await loadBookMetadata(for: book) }
    }

    func loadBookMetadata(for book: ZLibraryBook, force: Bool = false) async {
        guard isSignedIn else { return }
        let key = book.uniqueID
        let needDetail = force || bookDetails[key] == nil
        let needComments = force || bookComments[key] == nil
        guard needDetail || needComments else { return }

        if needDetail {
            loadingDetails.insert(key)
            detailErrors.removeValue(forKey: key)
        }
        if needComments {
            loadingComments.insert(key)
            commentsErrors.removeValue(forKey: key)
        }

        async let detailTask: Result<ZLibraryBook, Error>? = needDetail ? fetchDetailResult(book) : nil
        async let commentsTask: Result<ZLibraryCommentsResponse, Error>? = needComments ? fetchCommentsResult(book.id) : nil

        let (detailOutcome, commentsOutcome) = await (detailTask, commentsTask)

        if let detailOutcome {
            loadingDetails.remove(key)
            switch detailOutcome {
            case .success(let detailed):
                bookDetails[key] = detailed
            case .failure(ZLibraryError.sessionExpired):
                detailErrors[key] = ZLibraryError.sessionExpired.localizedDescription
                handleSessionExpired()
            case .failure(let error):
                detailErrors[key] = error.localizedDescription
            }
        }

        if let commentsOutcome {
            loadingComments.remove(key)
            switch commentsOutcome {
            case .success(let response):
                bookComments[key] = response
            case .failure(ZLibraryError.sessionExpired):
                commentsErrors[key] = ZLibraryError.sessionExpired.localizedDescription
                handleSessionExpired()
            case .failure(let error):
                commentsErrors[key] = error.localizedDescription
            }
        }
    }

    private func fetchDetailResult(_ book: ZLibraryBook) async -> Result<ZLibraryBook, Error> {
        do {
            return .success(try await client.fetchBookDetail(id: book.id, hash: book.hash))
        } catch {
            return .failure(error)
        }
    }

    private func fetchCommentsResult(_ bookID: String) async -> Result<ZLibraryCommentsResponse, Error> {
        do {
            return .success(try await client.fetchComments(bookID: bookID))
        } catch {
            return .failure(error)
        }
    }

    // MARK: Download

    func download(_ book: ZLibraryBook) {
        let id = book.uniqueID
        if case .downloading = downloads[id] { return }
        guard isSignedIn else {
            downloads[id] = .failed(ZLibraryError.notLoggedIn.localizedDescription)
            return
        }

        let targetDir = effectiveDownloadFolder
        downloads[id] = .downloading(received: 0, expected: book.filesize > 0 ? book.filesize : -1)

        let task = Task { [weak self] in
            guard let store = self else { return }
            do {
                let savedURL = try await store.client.downloadBook(book, to: targetDir) { [weak self] received, expected in
                    Task { @MainActor [weak self] in
                        guard let self, case .downloading = self.downloads[id] else { return }
                        self.downloads[id] = .downloading(received: received, expected: expected)
                    }
                }
                store.downloads[id] = .downloaded(savedURL)
                store.downloadTasks[id] = nil
                await store.registerDownloadedBook(at: savedURL, folder: targetDir)
                await store.refreshProfile()
            } catch ZLibraryError.sessionExpired {
                store.downloadTasks[id] = nil
                store.downloads[id] = .failed(ZLibraryError.sessionExpired.localizedDescription)
                store.handleSessionExpired()
            } catch ZLibraryError.cancelled {
                store.downloadTasks[id] = nil
                store.downloads.removeValue(forKey: id)
            } catch {
                store.downloadTasks[id] = nil
                store.downloads[id] = .failed(error.localizedDescription)
            }
        }
        downloadTasks[id] = task
    }

    func cancelDownload(_ book: ZLibraryBook) {
        let id = book.uniqueID
        downloadTasks[id]?.cancel()
        downloadTasks[id] = nil
        downloads.removeValue(forKey: id)
    }

    private func registerDownloadedBook(at fileURL: URL, folder: URL) async {
        let folderPath = folder.standardizedFileURL.path
        if let root = LibraryStore.shared.folders.first(where: { LibraryRules.isInside(folderPath, $0.path) }) {
            await LibraryStore.shared.refreshFolder(root.path)
        } else {
            await LibraryStore.shared.addFolders([folder])
        }
    }
}

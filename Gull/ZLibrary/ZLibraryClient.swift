import Foundation

// Ported EAPI client, redirect/origin scoping, and streaming download logic
// from https://github.com/heartleo/zlib (MIT License, Copyright (c) 2026 heartleo).

nonisolated enum ZLibraryRedirectFailure: Sendable {
    case redirectLoop
    case crossOriginFormRedirect
}

nonisolated final class ZLibraryRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    private struct TaskState {
        var count = 0
        var failure: ZLibraryRedirectFailure?
        var originalURL: URL?
        var originalMethod: String?
        var originalHadBody = false
    }

    private let lock = NSLock()
    private nonisolated(unsafe) var states: [Int: TaskState] = [:]

    func consumeFailure(for taskID: Int) -> ZLibraryRedirectFailure? {
        lock.lock()
        defer { lock.unlock() }
        return states.removeValue(forKey: taskID)?.failure
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        let decision = handleRedirect(taskID: task.taskIdentifier, originalRequest: task.originalRequest, newRequest: request)
        completionHandler(decision)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        // Keep failure entries until consumed if a failure was recorded; otherwise clean up.
        lock.lock()
        if let state = states[task.taskIdentifier], state.failure == nil {
            states.removeValue(forKey: task.taskIdentifier)
        }
        lock.unlock()
    }

    func handleRedirect(taskID: Int, originalRequest: URLRequest?, newRequest: URLRequest) -> URLRequest? {
        lock.lock()
        var state = states[taskID] ?? TaskState(
            count: 0,
            failure: nil,
            originalURL: originalRequest?.url,
            originalMethod: originalRequest?.httpMethod?.uppercased(),
            originalHadBody: originalRequest?.httpBody != nil || originalRequest?.httpBodyStream != nil
        )
        state.count += 1
        if state.count > ZLibraryConstants.maxRedirects {
            state.failure = .redirectLoop
            states[taskID] = state
            lock.unlock()
            return nil
        }
        states[taskID] = state
        lock.unlock()

        return ZLibraryClient.sanitizeRedirectRequest(
            originalURL: state.originalURL,
            originalMethod: state.originalMethod,
            originalHadBody: state.originalHadBody,
            newRequest: newRequest,
            onCrossOriginFormRedirect: { [weak self] in
                guard let self else { return }
                self.lock.lock()
                self.states[taskID]?.failure = .crossOriginFormRedirect
                self.lock.unlock()
            }
        )
    }
}

/// No-auto-redirect delegate used for unauthenticated mirror probes.
nonisolated private final class ZLibraryNoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// Streams a download task to a temporary file while tracking progress and
/// rejecting explicit HTML web pages before committing the file.
nonisolated private final class ZLibraryDownloadAdapter: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let tempURL: URL
    private let redirectDelegate: ZLibraryRedirectDelegate
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private let fallbackTitle: String
    private let fallbackExtension: String

    private var fileHandle: FileHandle?
    private var response: HTTPURLResponse?
    private var expectedBytes: Int64 = -1
    private var receivedBytes: Int64 = 0
    private var isRejectedHTML = false
    private var htmlPeek = Data()
    private var continuation: CheckedContinuation<(HTTPURLResponse, URL), Error>?
    private var resumed = false
    private var finishedError: Error?

    init(
        tempURL: URL,
        redirectDelegate: ZLibraryRedirectDelegate,
        fallbackTitle: String,
        fallbackExtension: String,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) {
        self.tempURL = tempURL
        self.redirectDelegate = redirectDelegate
        self.fallbackTitle = fallbackTitle
        self.fallbackExtension = fallbackExtension
        self.onProgress = onProgress
    }

    func run(session: URLSession, request: URLRequest) async throws -> (HTTPURLResponse, URL) {
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func finish(_ result: Result<(HTTPURLResponse, URL), Error>) {
        guard !resumed else { return }
        resumed = true
        try? fileHandle?.close()
        fileHandle = nil
        if case .failure = result {
            try? FileManager.default.removeItem(at: tempURL)
        }
        continuation?.resume(with: result)
        continuation = nil
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        let decision = redirectDelegate.handleRedirect(
            taskID: task.taskIdentifier,
            originalRequest: task.originalRequest,
            newRequest: request
        )
        completionHandler(decision)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            finishedError = ZLibraryError.downloadFailed("Unexpected non-HTTP response.")
            completionHandler(.cancel)
            return
        }
        self.response = http
        if http.statusCode != 200 {
            if ZLibraryBotDetection.isDiamWallStatus(http.statusCode) {
                let host = http.url.map(ZLibraryDomainPolicy.originString) ?? "unknown host"
                finishedError = ZLibraryError.botProtection(host: host)
            } else {
                finishedError = ZLibraryError.downloadFailed("HTTP \(http.statusCode)")
            }
            completionHandler(.cancel)
            return
        }

        expectedBytes = http.expectedContentLength
        let contentType = http.value(forHTTPHeaderField: "Content-Type")
        let candidateName = ZLibraryFilename.filename(
            from: http,
            fallbackURL: http.url,
            fallbackTitle: fallbackTitle,
            fallbackExtension: fallbackExtension
        )
        let ext = (candidateName as NSString).pathExtension.lowercased()
        if ZLibraryBotDetection.isExplicitHTMLContentType(contentType),
           ext != "html", ext != "htm", ext != "xhtml" {
            isRejectedHTML = true
            completionHandler(.allow)
            return
        }

        FileManager.default.createFile(
            atPath: tempURL.path,
            contents: nil,
            attributes: [.posixPermissions: 0o644]
        )
        do {
            fileHandle = try FileHandle(forWritingTo: tempURL)
            completionHandler(.allow)
        } catch {
            finishedError = ZLibraryError.downloadFailed("Could not create temporary file: \(error.localizedDescription)")
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if isRejectedHTML {
            if htmlPeek.count < 8192 {
                let remaining = 8192 - htmlPeek.count
                htmlPeek.append(data.prefix(remaining))
            }
            if htmlPeek.count >= 8192 {
                dataTask.cancel()
            }
            return
        }
        do {
            try fileHandle?.write(contentsOf: data)
            receivedBytes += Int64(data.count)
            onProgress(receivedBytes, expectedBytes)
        } catch {
            finishedError = ZLibraryError.downloadFailed("Failed writing file: \(error.localizedDescription)")
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let redirectFailure = redirectDelegate.consumeFailure(for: task.taskIdentifier) {
            switch redirectFailure {
            case .redirectLoop:
                finish(.failure(ZLibraryError.redirectLoop))
            case .crossOriginFormRedirect:
                finish(.failure(ZLibraryError.crossOriginFormRedirect))
            }
            return
        }

        if isRejectedHTML {
            let contentType = response?.value(forHTTPHeaderField: "Content-Type")
            let statusCode = response?.statusCode ?? 200
            if ZLibraryBotDetection.isBotProtectionResponse(statusCode: statusCode, contentType: contentType, body: htmlPeek) {
                let host = response?.url.map(ZLibraryDomainPolicy.originString) ?? "unknown host"
                finish(.failure(ZLibraryError.botProtection(host: host)))
            } else {
                finish(.failure(ZLibraryError.downloadFailed("The server sent a web page instead of the book.")))
            }
            return
        }

        if let finishedError {
            finish(.failure(finishedError))
            return
        }
        if let error {
            if (error as NSError).code == NSURLErrorCancelled {
                finish(.failure(ZLibraryError.cancelled))
            } else {
                finish(.failure(error))
            }
            return
        }
        guard let response else {
            finish(.failure(ZLibraryError.downloadFailed("Missing server response.")))
            return
        }
        finish(.success((response, tempURL)))
    }
}

actor ZLibraryClient {
    private var session: ZLibrarySession?
    private let redirectDelegate = ZLibraryRedirectDelegate()
    private let eapiSession: URLSession
    private let probeSession: URLSession

    init(session: ZLibrarySession? = nil) {
        self.session = session

        let eapiConfig = URLSessionConfiguration.ephemeral
        eapiConfig.httpCookieStorage = nil
        eapiConfig.httpShouldSetCookies = false
        eapiConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
        eapiConfig.timeoutIntervalForRequest = 60
        eapiConfig.timeoutIntervalForResource = 180
        self.eapiSession = URLSession(configuration: eapiConfig, delegate: redirectDelegate, delegateQueue: nil)

        let probeConfig = URLSessionConfiguration.ephemeral
        probeConfig.httpCookieStorage = nil
        probeConfig.httpShouldSetCookies = false
        probeConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
        probeConfig.timeoutIntervalForRequest = 12
        probeConfig.timeoutIntervalForResource = 15
        self.probeSession = URLSession(configuration: probeConfig, delegate: ZLibraryNoRedirectDelegate(), delegateQueue: nil)
    }

    func updateSession(_ session: ZLibrarySession?) {
        self.session = session
    }

    // MARK: Redirect helper (static for unit testing)

    nonisolated static func sanitizeRedirectRequest(
        originalURL: URL?,
        originalMethod: String?,
        originalHadBody: Bool,
        newRequest: URLRequest,
        onCrossOriginFormRedirect: () -> Void
    ) -> URLRequest? {
        guard let originalURL, let nextURL = newRequest.url else { return newRequest }
        if !ZLibraryDomainPolicy.sameOrigin(originalURL, nextURL) {
            if originalMethod == "POST" || originalHadBody {
                onCrossOriginFormRedirect()
                return nil
            }
            var stripped = newRequest
            stripped.setValue(nil, forHTTPHeaderField: "remix-userid")
            stripped.setValue(nil, forHTTPHeaderField: "remix-userkey")
            stripped.setValue(nil, forHTTPHeaderField: "Cookie")
            return stripped
        }
        return newRequest
    }

    // MARK: Auth

    func login(domain: String, email: String, password: String) async throws -> ZLibrarySession {
        let base = ZLibraryDomainPolicy.normalizeDomain(domain)
        guard ZLibraryDomainPolicy.parseHTTPSOrigin(base) != nil else {
            throw ZLibraryError.invalidDomain(domain)
        }
        let params: [(String, String)] = [
            ("email", email),
            ("password", password),
        ]
        let (json, response) = try await eapiRequest(
            domain: base,
            method: "POST",
            path: "/eapi/user/login",
            params: params,
            includeAuth: false
        )
        let success = ZLibraryJSON.intValue(json["success"]) ?? 0
        guard success == 1 else {
            let errorMessage = ZLibraryJSON.stringValue(json["error"])
            throw ZLibraryError.loginFailed(errorMessage)
        }
        guard let user = json["user"] as? [String: Any] else {
            throw ZLibraryError.loginFailed("Response missing user details.")
        }
        let id = ZLibraryJSON.stringValue(user["id"])
        let rawKey = ZLibraryJSON.stringValue(user["remix_userkey"])
        let userKey = rawKey.isEmpty ? ZLibraryJSON.stringValue(user["remix_user_key"]) : rawKey
        guard !id.isEmpty, !userKey.isEmpty else {
            throw ZLibraryError.loginFailed("Response missing session credentials.")
        }
        let finalDomain = response.url.map(ZLibraryDomainPolicy.originString).flatMap {
            ZLibraryDomainPolicy.parseHTTPSOrigin($0)?.absoluteString
        } ?? base
        let newSession = ZLibrarySession(
            domain: ZLibraryDomainPolicy.normalizeDomain(finalDomain),
            cookies: ["remix_userid": id, "remix_userkey": userKey]
        )
        self.session = newSession
        return newSession
    }

    // MARK: Profile

    func fetchProfile() async throws -> ZLibraryProfile {
        guard let session, session.isValid else { throw ZLibraryError.notLoggedIn }
        let (json, _) = try await eapiRequest(
            domain: session.domain,
            method: "GET",
            path: "/eapi/user/profile",
            params: [],
            includeAuth: true
        )
        let success = ZLibraryJSON.intValue(json["success"]) ?? 0
        guard success == 1, let user = json["user"] as? [String: Any] else {
            throw ZLibraryError.decodingFailed(ZLibraryJSON.stringValue(json["error"]))
        }
        return ZLibraryJSON.parseProfile(user)
    }

    // MARK: Search

    func search(_ options: ZLibrarySearchOptions) async throws -> ZLibrarySearchResult {
        guard let session, session.isValid else { throw ZLibraryError.notLoggedIn }
        let page = max(1, options.page)
        let limit = options.limit <= 0 ? ZLibraryConstants.defaultSearchLimit : min(options.limit, ZLibraryConstants.maxSearchLimit)

        var params: [(String, String)] = [
            ("message", options.query),
            ("page", String(page)),
            ("limit", String(limit)),
        ]
        if options.exact { params.append(("e", "1")) }
        if options.fromYear > 0 { params.append(("yearFrom", String(options.fromYear))) }
        if options.toYear > 0 { params.append(("yearTo", String(options.toYear))) }
        for lang in options.languages where !lang.isEmpty {
            params.append(("languages[]", lang.lowercased()))
        }
        for ext in options.extensions where !ext.isEmpty {
            params.append(("extensions[]", ext.lowercased()))
        }
        if !options.order.rawValue.isEmpty {
            params.append(("order", options.order.rawValue))
        }

        let backoffMS: [UInt64] = [300, 800]
        var attempt = 0
        while true {
            do {
                let (json, _) = try await eapiRequest(
                    domain: session.domain,
                    method: "POST",
                    path: "/eapi/book/search",
                    params: params,
                    includeAuth: true
                )
                let success = ZLibraryJSON.intValue(json["success"]) ?? 0
                guard success == 1 else {
                    let message = ZLibraryJSON.stringValue(json["error"])
                    throw ZLibraryError.decodingFailed(message.isEmpty ? "Search failed." : message)
                }
                let rawBooks = json["books"] as? [[String: Any]] ?? []
                let books = rawBooks.compactMap { ZLibraryJSON.parseBook($0) }
                let pagination = json["pagination"] as? [String: Any]
                let current = ZLibraryJSON.intValue(pagination?["current"]).flatMap { $0 > 0 ? $0 : nil } ?? page
                let total = max(1, ZLibraryJSON.intValue(pagination?["total_pages"]) ?? 1)
                return ZLibrarySearchResult(books: books, currentPage: current, totalPages: total)
            } catch ZLibraryError.httpStatus(let code, _) where (code == 502 || code == 503 || code == 504) && attempt < backoffMS.count {
                let jitter = Double.random(in: 0.8...1.2)
                let delay = UInt64(Double(backoffMS[attempt]) * jitter)
                attempt += 1
                try await Task.sleep(for: .milliseconds(delay))
            }
        }
    }

    // MARK: Book detail, comments & download

    func fetchBookDetail(id: String, hash: String) async throws -> ZLibraryBook {
        guard let session, session.isValid else { throw ZLibraryError.notLoggedIn }
        guard !id.isEmpty, !hash.isEmpty else {
            throw ZLibraryError.invalidBookRef("\(id):\(hash)")
        }
        let escapedID = ZLibraryDomainPolicy.escapePathSegment(id)
        let escapedHash = ZLibraryDomainPolicy.escapePathSegment(hash)
        let (json, _) = try await eapiRequest(
            domain: session.domain,
            method: "GET",
            path: "/eapi/book/\(escapedID)/\(escapedHash)",
            params: [],
            includeAuth: true
        )
        let success = ZLibraryJSON.intValue(json["success"]) ?? 0
        guard success == 1, let bookDict = json["book"] as? [String: Any] else {
            let message = ZLibraryJSON.stringValue(json["error"])
            throw ZLibraryError.decodingFailed(message.isEmpty ? "Book details unavailable." : message)
        }
        guard var book = ZLibraryJSON.parseBook(bookDict) else {
            throw ZLibraryError.decodingFailed("Could not parse book details.")
        }
        if book.id.isEmpty { book.id = id }
        if book.hash.isEmpty { book.hash = hash }
        return book
    }

    func fetchComments(bookID: String) async throws -> ZLibraryCommentsResponse {
        guard let session, session.isValid else { throw ZLibraryError.notLoggedIn }
        let trimmed = bookID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ZLibraryCommentsResponse(comments: [], commentsDisabled: false)
        }
        let escapedID = ZLibraryDomainPolicy.escapePathSegment(trimmed)
        let (json, _) = try await eapiRequest(
            domain: session.domain,
            method: "GET",
            path: "/papi/comments/book/\(escapedID)/0",
            params: [],
            includeAuth: true,
            sendSourceHeader: false
        )
        let success = ZLibraryJSON.intValue(json["success"]) ?? 0
        guard success == 1 else {
            let message = ZLibraryJSON.stringValue(json["error"])
            throw ZLibraryError.decodingFailed(message.isEmpty ? "Comments unavailable." : message)
        }
        return ZLibraryJSON.parseCommentsResponse(json)
    }

    func resolveDownloadURL(for book: ZLibraryBook) async throws -> URL {
        guard let session, session.isValid else { throw ZLibraryError.notLoggedIn }
        guard let endpoint = book.downloadEndpoint(domain: session.domain) else {
            throw ZLibraryError.downloadFailed("Book has no download link.")
        }
        guard let domainURL = ZLibraryDomainPolicy.parseHTTPSOrigin(session.domain),
              ZLibraryDomainPolicy.sameOrigin(domainURL, endpoint),
              endpoint.path.hasPrefix("/eapi/book/"),
              endpoint.path.hasSuffix("/file")
        else {
            return endpoint
        }

        let (json, _) = try await eapiRequest(
            domain: session.domain,
            method: "GET",
            path: endpoint.path,
            params: [],
            includeAuth: true
        )
        let success = ZLibraryJSON.intValue(json["success"]) ?? 0
        guard success == 1 else {
            let message = ZLibraryJSON.stringValue(json["error"])
            throw ZLibraryError.downloadFailed("EAPI file request failed: \(message.isEmpty ? "unknown error" : message)")
        }

        let fileDict = json["file"] as? [String: Any]
        let candidates = [
            ZLibraryJSON.stringValue(fileDict?["downloadLink"]),
            ZLibraryJSON.stringValue(json["downloadLink"]),
            ZLibraryJSON.stringValue(json["url"]),
            ZLibraryJSON.stringValue(json["link"]),
        ]
        guard let rawLink = candidates.first(where: { !$0.isEmpty }),
              let absolute = ZLibraryDomainPolicy.absolutizeURL(base: session.domain, href: rawLink),
              let url = URL(string: absolute)
        else {
            throw ZLibraryError.downloadFailed("Z-Library did not return a download link for this book.")
        }
        return url
    }

    func downloadBook(
        _ book: ZLibraryBook,
        to directory: URL,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> URL {
        guard let session, session.isValid else { throw ZLibraryError.notLoggedIn }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let downloadURL = try await resolveDownloadURL(for: book)
        let domainURL = ZLibraryDomainPolicy.parseHTTPSOrigin(session.domain)

        var lastError: Error?
        let maxAttempts = ZLibraryConstants.maxDownloadRetries + 1
        for attempt in 0..<maxAttempts {
            try Task.checkCancellation()
            var request = URLRequest(url: downloadURL)
            request.httpMethod = "GET"
            request.setValue(ZLibraryConstants.userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
            request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
            request.setValue("\(ZLibraryDomainPolicy.normalizeDomain(session.domain))/", forHTTPHeaderField: "Referer")

            // Send cookies ONLY to the exact same origin as the Z-Library domain.
            if ZLibraryDomainPolicy.sameOrigin(domainURL, downloadURL) {
                request.setValue(cookieHeader(from: session.cookies), forHTTPHeaderField: "Cookie")
            }

            let tempURL = directory.appendingPathComponent(".gull-zlib-\(UUID().uuidString).part")
            let dlConfig = URLSessionConfiguration.ephemeral
            dlConfig.httpCookieStorage = nil
            dlConfig.httpShouldSetCookies = false
            dlConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
            dlConfig.timeoutIntervalForRequest = 120
            dlConfig.timeoutIntervalForResource = 3600

            let adapter = ZLibraryDownloadAdapter(
                tempURL: tempURL,
                redirectDelegate: redirectDelegate,
                fallbackTitle: book.title,
                fallbackExtension: book.normalizedExtension,
                onProgress: onProgress
            )
            let dlSession = URLSession(configuration: dlConfig, delegate: adapter, delegateQueue: nil)
            defer { dlSession.finishTasksAndInvalidate() }

            do {
                let (response, completedTemp) = try await adapter.run(session: dlSession, request: request)
                let filename = ZLibraryFilename.filename(
                    from: response,
                    fallbackURL: response.url,
                    fallbackTitle: book.title,
                    fallbackExtension: book.normalizedExtension
                )
                let destination = ZLibraryFilename.uniqueURL(in: directory, filename: filename)
                try FileManager.default.moveItem(at: completedTemp, to: destination)
                return destination
            } catch let error as ZLibraryError {
                if case .downloadFailed(let msg) = error,
                   (msg == "HTTP 502" || msg == "HTTP 503" || msg == "HTTP 504"),
                   attempt + 1 < maxAttempts {
                    lastError = error
                    try await Task.sleep(for: .seconds(1 << attempt))
                    continue
                }
                throw error
            } catch {
                if Task.isCancelled || (error as NSError).code == NSURLErrorCancelled {
                    throw ZLibraryError.cancelled
                }
                lastError = error
                if attempt + 1 < maxAttempts {
                    try await Task.sleep(for: .seconds(1 << attempt))
                    continue
                }
            }
        }
        throw lastError ?? ZLibraryError.downloadFailed("Download failed.")
    }

    // MARK: Mirror probe

    func probeMirror(_ rawDomain: String) async -> ZLibraryMirrorStatus {
        guard let origin = ZLibraryDomainPolicy.parseHTTPSOrigin(rawDomain) else {
            return ZLibraryMirrorStatus(domain: rawDomain, status: .invalidDomain, detail: "Must be an HTTPS origin.")
        }
        var currentURL = origin.appendingPathComponent("eapi/info/domains")
        var visited: Set<String> = []
        var sawDiamWallCookie = false

        for _ in 0...3 {
            guard !visited.contains(currentURL.absoluteString) else {
                return ZLibraryMirrorStatus(domain: origin.absoluteString, status: .redirectLoop, detail: "Redirect loop.")
            }
            visited.insert(currentURL.absoluteString)

            var request = URLRequest(url: currentURL)
            request.httpMethod = "GET"
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue(ZLibraryConstants.sourceHeader, forHTTPHeaderField: "source")
            request.setValue(ZLibraryConstants.userAgent, forHTTPHeaderField: "User-Agent")

            do {
                let (data, response) = try await probeSession.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    return ZLibraryMirrorStatus(domain: origin.absoluteString, status: .networkError, detail: "Non-HTTP response.")
                }
                let setCookies = http.allHeaderFields.compactMap { key, value -> String? in
                    (key as? String)?.lowercased() == "set-cookie" ? (value as? String) : nil
                }
                if setCookies.contains(where: { $0.contains("__diamwall") }) {
                    sawDiamWallCookie = true
                }
                if (300...399).contains(http.statusCode),
                   let location = http.value(forHTTPHeaderField: "Location"),
                   let next = URL(string: location, relativeTo: currentURL)?.absoluteURL {
                    currentURL = next
                    continue
                }
                let snippet = data.prefix(65_536)
                let contentType = http.value(forHTTPHeaderField: "Content-Type")
                if ZLibraryBotDetection.isEAPIChallengeOrBotProtection(
                    statusCode: http.statusCode,
                    contentType: contentType,
                    body: Data(snippet)
                ) {
                    return ZLibraryMirrorStatus(domain: origin.absoluteString, status: .diamwallBlocked, detail: "Blocked by DiamWall or bot protection.")
                }
                guard http.statusCode == 200 else {
                    return ZLibraryMirrorStatus(
                        domain: origin.absoluteString,
                        status: sawDiamWallCookie ? .challenged : .httpError,
                        detail: "HTTP \(http.statusCode)"
                    )
                }
                guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      ZLibraryJSON.intValue(json["success"]) == 1,
                      json["domains"] is [Any]
                else {
                    return ZLibraryMirrorStatus(
                        domain: origin.absoluteString,
                        status: sawDiamWallCookie ? .challenged : .httpError,
                        detail: "Unexpected response from /eapi/info/domains."
                    )
                }
                return ZLibraryMirrorStatus(domain: origin.absoluteString, status: .healthy, detail: "Reachable")
            } catch {
                return ZLibraryMirrorStatus(domain: origin.absoluteString, status: .networkError, detail: error.localizedDescription)
            }
        }
        return ZLibraryMirrorStatus(
            domain: origin.absoluteString,
            status: sawDiamWallCookie ? .challenged : .redirectLoop,
            detail: "Exceeded redirect limit."
        )
    }

    // MARK: Core EAPI request

    private func runDataRequest(_ request: URLRequest) async throws -> (Data, URLResponse) {
        final class Box: @unchecked Sendable {
            var task: URLSessionDataTask?
        }
        let box = Box()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = self.eapiSession.dataTask(with: request) { data, response, error in
                    let taskID = box.task?.taskIdentifier ?? 0
                    if let failure = self.redirectDelegate.consumeFailure(for: taskID) {
                        switch failure {
                        case .redirectLoop:
                            continuation.resume(throwing: ZLibraryError.redirectLoop)
                        case .crossOriginFormRedirect:
                            continuation.resume(throwing: ZLibraryError.crossOriginFormRedirect)
                        }
                        return
                    }
                    if let error {
                        if (error as NSError).code == NSURLErrorCancelled {
                            continuation.resume(throwing: ZLibraryError.cancelled)
                        } else {
                            continuation.resume(throwing: error)
                        }
                        return
                    }
                    guard let data, let response else {
                        continuation.resume(throwing: ZLibraryError.decodingFailed("Empty response."))
                        return
                    }
                    continuation.resume(returning: (data, response))
                }
                box.task = task
                task.resume()
            }
        } onCancel: {
            box.task?.cancel()
        }
    }

    private func eapiRequest(
        domain: String,
        method: String,
        path: String,
        params: [(String, String)],
        includeAuth: Bool,
        sendSourceHeader: Bool = true
    ) async throws -> ([String: Any], HTTPURLResponse) {
        let base = ZLibraryDomainPolicy.normalizeDomain(domain)
        guard var components = URLComponents(string: base + path) else {
            throw ZLibraryError.invalidDomain(domain)
        }
        var request: URLRequest
        if method == "GET" {
            if !params.isEmpty {
                components.queryItems = params.map { URLQueryItem(name: $0.0, value: $0.1) }
            }
            guard let url = components.url else { throw ZLibraryError.invalidDomain(domain) }
            request = URLRequest(url: url)
        } else {
            guard let url = components.url else { throw ZLibraryError.invalidDomain(domain) }
            request = URLRequest(url: url)
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = formEncode(params).data(using: .utf8)
        }
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if sendSourceHeader {
            request.setValue(ZLibraryConstants.sourceHeader, forHTTPHeaderField: "source")
        }
        request.setValue(ZLibraryConstants.userAgent, forHTTPHeaderField: "User-Agent")

        if includeAuth, let session, session.isValid {
            request.setValue(session.userID, forHTTPHeaderField: "remix-userid")
            request.setValue(session.userKey, forHTTPHeaderField: "remix-userkey")
            request.setValue(cookieHeader(from: session.cookies), forHTTPHeaderField: "Cookie")
        }

        let (data, response) = try await runDataRequest(request)
        if data.count > ZLibraryConstants.maxEAPIResponseBytes {
            throw ZLibraryError.responseTooLarge
        }
        guard let http = response as? HTTPURLResponse else {
            throw ZLibraryError.decodingFailed("Non-HTTP response.")
        }

        let contentType = http.value(forHTTPHeaderField: "Content-Type")
        if ZLibraryBotDetection.isEAPIChallengeOrBotProtection(
            statusCode: http.statusCode,
            contentType: contentType,
            body: data
        ) {
            let host = http.url.map(ZLibraryDomainPolicy.originString) ?? base
            throw ZLibraryError.botProtection(host: host)
        }

        let decodedObject = try? JSONSerialization.jsonObject(with: data)
        let json = decodedObject as? [String: Any]

        // Non-2xx without an EAPI `success` envelope is an HTTP error.
        if !(200..<300).contains(http.statusCode), json?["success"] == nil {
            let snippet = String(decoding: data.prefix(256), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw ZLibraryError.httpStatus(http.statusCode, snippet.isEmpty ? nil : snippet)
        }
        guard let json else {
            throw ZLibraryError.decodingFailed("Response was not valid JSON.")
        }

        if Self.isSessionExpiredResponse(path: path, includeAuth: includeAuth, hasSavedUserKey: !(session?.userKey.isEmpty ?? true), json: json) {
            throw ZLibraryError.sessionExpired
        }
        return (json, http)
    }

    nonisolated static func isSessionExpiredResponse(
        path: String,
        includeAuth: Bool,
        hasSavedUserKey: Bool,
        json: [String: Any]
    ) -> Bool {
        guard includeAuth, path != "/eapi/user/login", hasSavedUserKey else { return false }
        guard let successRaw = json["success"], ZLibraryJSON.intValue(successRaw) == 0 else { return false }
        let message = ZLibraryJSON.stringValue(json["error"]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return message == "invalid credentials" || message == "please login"
    }

    private func formEncode(_ params: [(String, String)]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._* ")
        return params.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed)?.replacingOccurrences(of: " ", with: "+") ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed)?.replacingOccurrences(of: " ", with: "+") ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
    }

    private func cookieHeader(from cookies: [String: String]) -> String {
        cookies.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
    }
}

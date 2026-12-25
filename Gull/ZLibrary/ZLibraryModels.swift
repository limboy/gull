import Foundation

// Ported protocol shapes, domain policy, DiamWall detection, and filename
// sanitization from https://github.com/heartleo/zlib (MIT License,
// Copyright (c) 2026 heartleo).

nonisolated enum ZLibraryConstants {
    static let defaultDomain = "https://z-lib.gd"
    static let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    static let sourceHeader = "android"
    static let maxEAPIResponseBytes = 32 * 1024 * 1024
    static let maxRedirects = 10
    static let maxDownloadRetries = 3
    static let maxSearchLimit = 50
    static let defaultSearchLimit = 25

    static let allowedDomainSuffixes: [String] = [
        "1lib.sk",
        "article.sk",
        "articles.sk",
        "z-lib.by",
        "z-lib.fm",
        "z-lib.gd",
        "z-lib.gl",
        "z-lib.sk",
        "z-library.ec",
        "z-library.im",
        "z-library.qa",
        "z-library.sk",
        "z-library.website",
        "zlib.bz",
    ]
}

nonisolated enum ZLibraryError: LocalizedError, Sendable, Equatable {
    case invalidDomain(String)
    case notLoggedIn
    case loginFailed(String)
    case sessionExpired
    case botProtection(host: String)
    case redirectLoop
    case crossOriginFormRedirect
    case invalidBookRef(String)
    case httpStatus(Int, String?)
    case downloadFailed(String)
    case invalidCookieFile(String)
    case missingSessionCookies
    case responseTooLarge
    case decodingFailed(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .invalidDomain(let domain):
            "Invalid Z-Library domain: \(domain). Use an HTTPS origin such as https://z-lib.gd."
        case .notLoggedIn:
            "Not signed in to Z-Library. Sign in or import a Netscape cookie file in Settings › Z-Library."
        case .loginFailed(let message):
            message.isEmpty
                ? "Sign-in failed. If your credentials are correct, Z-Library may reject API login for this account—import a browser cookie file instead."
                : message
        case .sessionExpired:
            "Your Z-Library session expired. Sign in again or import a fresh cookie file in Settings › Z-Library."
        case .botProtection(let host):
            "Blocked by bot protection or a DiamWall challenge on \(host). Try another mirror or import browser cookies."
        case .redirectLoop:
            "Too many redirects while contacting Z-Library."
        case .crossOriginFormRedirect:
            "Refused a cross-origin redirect for a form request."
        case .invalidBookRef(let ref):
            "Invalid book reference: \(ref)."
        case .httpStatus(let code, let detail):
            if let detail, !detail.isEmpty {
                "Server returned HTTP \(code): \(detail)"
            } else {
                "Server returned HTTP \(code)."
            }
        case .downloadFailed(let message):
            message
        case .invalidCookieFile(let message):
            message
        case .missingSessionCookies:
            "Cookie file did not contain unexpired root-path remix_userid and remix_userkey cookies for this domain."
        case .responseTooLarge:
            "Z-Library response exceeded the 32 MB limit."
        case .decodingFailed(let message):
            "Failed to parse Z-Library response: \(message)"
        case .cancelled:
            "Operation cancelled."
        }
    }
}

nonisolated struct ZLibrarySession: Codable, Sendable, Equatable {
    var domain: String
    var cookies: [String: String]

    var userID: String { cookies["remix_userid"] ?? "" }
    var userKey: String { cookies["remix_userkey"] ?? "" }
    var isValid: Bool { !userID.isEmpty && !userKey.isEmpty }
}

nonisolated struct ZLibraryBook: Identifiable, Hashable, Sendable {
    var contentType: String = "book"
    var id: String
    var hash: String
    var title: String
    var author: String = ""
    var year: String = ""
    var publisher: String = ""
    var identifier: String = ""
    var isbn: String = ""
    var language: String = ""
    var coverURL: String = ""
    var fileExtension: String = ""
    var filesize: Int64 = 0
    var filesizeString: String = ""
    var href: String = ""
    var dl: String = ""
    var description: String = ""
    var pages: String = ""
    var interestScore: String = ""
    var qualityScore: String = ""
    var edition: String = ""
    var series: String = ""
    var volume: String = ""
    var categories: [String] = []
    var md5: String = ""
    var kindleAvailable: Bool = false

    var ref: String { "\(id):\(hash)" }
    var uniqueID: String { "\(id):\(hash)" }
    var normalizedExtension: String { fileExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    var isSupportedByGull: Bool { BookFormat.supportedExtensions.contains(normalizedExtension) }

    var displayRating: String? { Self.positiveScore(interestScore) }
    var displayQuality: String? { Self.positiveScore(qualityScore) }

    var displaySize: String {
        if !filesizeString.isEmpty { return filesizeString }
        guard filesize > 0 else { return "" }
        return ByteCountFormatter.string(fromByteCount: filesize, countStyle: .file)
    }

    private static func positiveScore(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let value = Double(trimmed), value > 0 else { return nil }
        return String(format: "%.1f", value)
    }

    func downloadEndpoint(domain: String) -> URL? {
        let base = ZLibraryDomainPolicy.normalizeDomain(domain)
        if !id.isEmpty, !hash.isEmpty {
            let escapedID = ZLibraryDomainPolicy.escapePathSegment(id)
            let escapedHash = ZLibraryDomainPolicy.escapePathSegment(hash)
            return URL(string: "\(base)/eapi/book/\(escapedID)/\(escapedHash)/file")
        }
        guard let abs = ZLibraryDomainPolicy.absolutizeURL(base: base, href: dl) else { return nil }
        return URL(string: abs)
    }
}

nonisolated struct ZLibrarySearchOptions: Sendable, Equatable {
    enum Order: String, CaseIterable, Identifiable, Sendable {
        case bestmatch = ""
        case popular = "popular"
        case newest = "date_saved"
        case year = "year"
        case title = "title"

        var id: String { rawValue }
        var label: String {
            switch self {
            case .bestmatch: "Best match"
            case .popular: "Most popular"
            case .newest: "Newest"
            case .year: "Year"
            case .title: "Title"
            }
        }
    }

    var query: String
    var page: Int = 1
    var limit: Int = ZLibraryConstants.defaultSearchLimit
    var exact: Bool = false
    var fromYear: Int = 0
    var toYear: Int = 0
    var languages: [String] = []
    var extensions: [String] = []
    var order: Order = .bestmatch
}

nonisolated struct ZLibrarySearchResult: Sendable {
    var books: [ZLibraryBook]
    var currentPage: Int
    var totalPages: Int
}

nonisolated struct ZLibraryProfile: Sendable, Equatable {
    var id: String
    var name: String
    var email: String
    var downloadsToday: Int
    var downloadsLimit: Int
    var quotaKnown: Bool

    var remaining: Int { max(0, downloadsLimit - downloadsToday) }
}

nonisolated struct ZLibraryComment: Identifiable, Hashable, Sendable {
    var id: String
    var parentID: String?
    var userID: String = ""
    var userName: String = "Reader"
    var userAvatar: String = ""
    var text: String
    var date: String = ""
    var dateRelative: String = ""
    var isPremium: Bool = false

    var displayDate: String {
        dateRelative.isEmpty ? date : dateRelative
    }
}

nonisolated struct ZLibraryCommentThread: Identifiable, Hashable, Sendable {
    var comment: ZLibraryComment
    var replies: [ZLibraryComment] = []
    var missingParent: Bool = false

    var id: String { comment.id }
}

nonisolated struct ZLibraryCommentsResponse: Sendable, Equatable {
    var comments: [ZLibraryComment]
    var commentsDisabled: Bool

    var count: Int { comments.count }

    /// Threads flat comments returned by `/papi/comments/book/{id}/0` using `parentID`.
    /// Replies whose parent is absent stay visible as standalone items marked `missingParent`.
    var threads: [ZLibraryCommentThread] {
        let byID = Dictionary(comments.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var repliesByParent: [String: [ZLibraryComment]] = [:]
        var roots: [ZLibraryCommentThread] = []

        for comment in comments {
            if let parentID = comment.parentID, !parentID.isEmpty {
                if byID[parentID] != nil {
                    repliesByParent[parentID, default: []].append(comment)
                } else {
                    roots.append(ZLibraryCommentThread(comment: comment, missingParent: true))
                }
            } else {
                roots.append(ZLibraryCommentThread(comment: comment))
            }
        }

        return roots.map { thread in
            var copy = thread
            copy.replies = Self.collectReplies(rootID: thread.comment.id, map: repliesByParent)
            return copy
        }
    }

    private static func collectReplies(rootID: String, map: [String: [ZLibraryComment]]) -> [ZLibraryComment] {
        var collected: [ZLibraryComment] = []
        var visited: Set<String> = [rootID]
        var queue = map[rootID] ?? []
        var index = 0
        while index < queue.count {
            let reply = queue[index]
            index += 1
            guard visited.insert(reply.id).inserted else { continue }
            collected.append(reply)
            if let nested = map[reply.id] {
                queue.append(contentsOf: nested)
            }
        }
        return collected
    }
}

// MARK: - HTML text decoding

nonisolated enum ZLibraryHTMLText {
    private static let blockBreakRegex = try! NSRegularExpression(
        pattern: #"<\s*(?:br\s*/?|/p|/div|/li|/h[1-6])\s*>"#,
        options: [.caseInsensitive]
    )
    private static let tagRegex = try! NSRegularExpression(pattern: #"<[^>]+>"#)
    private static let entityRegex = try! NSRegularExpression(pattern: #"&(#x[0-9A-Fa-f]+|#[0-9]+|[A-Za-z][A-Za-z0-9]*);"#)
    private static let multiNewlineRegex = try! NSRegularExpression(pattern: #"\n{3,}"#)

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let ns = text as NSString
        let matches = entityRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }

        var output = ""
        var last = 0
        for match in matches {
            output += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            let token = ns.substring(with: match.range(at: 1))
            if let replacement = resolveEntity(token) {
                output += replacement
            } else {
                output += ns.substring(with: match.range)
            }
            last = match.range.location + match.range.length
        }
        output += ns.substring(from: last)
        return output
    }

    static func htmlToPlainText(_ html: String) -> String {
        guard !html.isEmpty else { return "" }
        let fullRange = NSRange(html.startIndex..<html.endIndex, in: html)
        let withBreaks = blockBreakRegex.stringByReplacingMatches(in: html, range: fullRange, withTemplate: "\n")
        let breaksRange = NSRange(withBreaks.startIndex..<withBreaks.endIndex, in: withBreaks)
        let stripped = tagRegex.stringByReplacingMatches(in: withBreaks, range: breaksRange, withTemplate: "")
        let decoded = decodeEntities(stripped)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let decodedRange = NSRange(decoded.startIndex..<decoded.endIndex, in: decoded)
        let collapsed = multiNewlineRegex.stringByReplacingMatches(in: decoded, range: decodedRange, withTemplate: "\n\n")
        return collapsed
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func resolveEntity(_ token: String) -> String? {
        if token.hasPrefix("#x") || token.hasPrefix("#X") {
            let hex = String(token.dropFirst(2))
            guard let code = UInt32(hex, radix: 16), let scalar = Unicode.Scalar(code) else { return nil }
            return String(scalar)
        }
        if token.hasPrefix("#") {
            let dec = String(token.dropFirst())
            guard let code = UInt32(dec, radix: 10), let scalar = Unicode.Scalar(code) else { return nil }
            return String(scalar)
        }
        switch token {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        default:
            guard let code = HTMLEntities.table[token], let scalar = Unicode.Scalar(code) else { return nil }
            return String(scalar)
        }
    }
}

nonisolated struct ZLibraryMirrorStatus: Identifiable, Sendable, Equatable {
    enum Status: String, Sendable {
        case healthy
        case challenged
        case diamwallBlocked
        case redirectLoop
        case httpError
        case networkError
        case invalidDomain
    }

    var domain: String
    var status: Status
    var detail: String = ""
    var id: String { domain }
}

// MARK: - Domain policy

nonisolated enum ZLibraryDomainPolicy {
    static func normalizeDomain(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") { value.removeLast() }
        return value
    }

    /// Parses a strict HTTPS origin (no userinfo, port, path, query, or fragment).
    static func parseHTTPSOrigin(_ raw: String) -> URL? {
        let normalized = normalizeDomain(raw)
        guard !normalized.isEmpty,
              let components = URLComponents(string: normalized),
              let scheme = components.scheme?.lowercased(), scheme == "https",
              components.user == nil, components.password == nil,
              components.port == nil,
              components.query == nil, components.fragment == nil,
              components.path.isEmpty || components.path == "/",
              let rawHost = components.host, !rawHost.isEmpty
        else { return nil }

        var host = rawHost.lowercased()
        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty else { return nil }

        var clean = URLComponents()
        clean.scheme = "https"
        clean.host = host
        return clean.url
    }

    static func isAllowlistedHost(_ host: String) -> Bool {
        var lowered = host.lowercased()
        while lowered.hasSuffix(".") { lowered.removeLast() }
        return ZLibraryConstants.allowedDomainSuffixes.contains { suffix in
            lowered == suffix || lowered.hasSuffix("." + suffix)
        }
    }

    /// Validates an HTTPS origin against the built-in allowlist (or user-verified mirrors).
    static func parseAllowedDomain(_ raw: String, customMirrors: [String] = []) -> URL? {
        guard let url = parseHTTPSOrigin(raw), let host = url.host?.lowercased() else { return nil }
        if isAllowlistedHost(host) { return url }
        let isCustomMirror = customMirrors.contains { mirror in
            guard let mirrorURL = parseHTTPSOrigin(mirror), let mirrorHost = mirrorURL.host?.lowercased() else {
                return false
            }
            return mirrorHost == host
        }
        return isCustomMirror ? url : nil
    }

    /// Compares scheme + host (case-insensitive; includes port if present).
    static func sameOrigin(_ a: URL?, _ b: URL?) -> Bool {
        guard let a, let b,
              let schemeA = a.scheme?.lowercased(),
              let schemeB = b.scheme?.lowercased(),
              schemeA == schemeB,
              let hostA = a.host?.lowercased(),
              let hostB = b.host?.lowercased(),
              !hostA.isEmpty
        else { return false }
        let portA = normalizedPort(a)
        let portB = normalizedPort(b)
        return hostA == hostB && portA == portB
    }

    private static func normalizedPort(_ url: URL) -> Int? {
        if let port = url.port { return port }
        switch url.scheme?.lowercased() {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }

    static func originString(_ url: URL) -> String {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return "" }
        if let port = url.port {
            return "\(scheme)://\(host):\(port)"
        }
        return "\(scheme)://\(host)"
    }

    static func absolutizeURL(base: String, href: String) -> String? {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return trimmed
        }
        let normalizedBase = normalizeDomain(base)
        if trimmed.hasPrefix("/") {
            return normalizedBase + trimmed
        }
        return normalizedBase + "/" + trimmed
    }

    static func escapePathSegment(_ value: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

// MARK: - Bot / DiamWall detection

nonisolated enum ZLibraryBotDetection {
    private static let challengeRegex = try! NSRegularExpression(pattern: #"'([0-9A-Fa-f]{40})','c_token="#)
    private static let diamWallTitleRegex = try! NSRegularExpression(
        pattern: #"<title[^>]*>[^<]*diamwall[^<]*</title>"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators]
    )

    static func isDiamWallStatus(_ code: Int) -> Bool {
        code == 513 || code == 517
    }

    static func isHTMLContentType(_ contentType: String?) -> Bool {
        guard let raw = contentType?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return true
        }
        let mediaType = raw.split(separator: ";", maxSplits: 1)[0]
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !mediaType.isEmpty else { return true }
        return mediaType == "text/html" || mediaType == "application/xhtml+xml"
    }

    /// Strict check used on downloads (only rejects explicit HTML content types).
    static func isExplicitHTMLContentType(_ contentType: String?) -> Bool {
        guard let raw = contentType?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        let mediaType = raw.split(separator: ";", maxSplits: 1)[0]
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return mediaType == "text/html" || mediaType == "application/xhtml+xml"
    }

    static func isChallengePage(_ html: String) -> Bool {
        guard html.utf8.count < 20_000 else { return false }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        return challengeRegex.firstMatch(in: html, range: range) != nil
    }

    static func isBotProtectionResponse(statusCode: Int, contentType: String?, body: Data) -> Bool {
        if isDiamWallStatus(statusCode) { return true }
        guard isHTMLContentType(contentType) else { return false }
        let text = String(decoding: body, as: UTF8.self)
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return diamWallTitleRegex.firstMatch(in: text, range: range) != nil
    }

    static func isEAPIChallengeOrBotProtection(statusCode: Int, contentType: String?, body: Data) -> Bool {
        if isHTMLContentType(contentType) {
            let text = String(decoding: body, as: UTF8.self)
            if isChallengePage(text) { return true }
        }
        return isBotProtectionResponse(statusCode: statusCode, contentType: contentType, body: body)
    }
}

// MARK: - Filename sanitization

nonisolated enum ZLibraryFilename {
    private static let zLibSuffixRegex = try! NSRegularExpression(
        pattern: #"\s*\([^)]*z-lib[^)]*\)\s*(?=(\.[^./\\]+)?$)"#,
        options: [.caseInsensitive]
    )

    private static let windowsReserved: Set<String> = [
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
    ]

    static func filename(from response: HTTPURLResponse?, fallbackURL: URL?, fallbackTitle: String? = nil, fallbackExtension: String? = nil) -> String {
        if let disposition = response?.value(forHTTPHeaderField: "Content-Disposition"),
           let parsed = parseContentDispositionFilename(disposition) {
            return sanitize(clean(parsed))
        }
        if let urlName = fallbackURL?.lastPathComponent, !urlName.isEmpty, urlName != "/", urlName != "file" {
            let decoded = urlName.removingPercentEncoding ?? urlName
            return sanitize(clean(decoded))
        }
        if let title = fallbackTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            let ext = fallbackExtension?.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased() ?? ""
            let name = ext.isEmpty ? title : "\(title).\(ext)"
            return sanitize(clean(name))
        }
        return "download"
    }

    static func parseContentDispositionFilename(_ header: String) -> String? {
        let parts = header.split(separator: ";").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        // Prefer RFC 5987 filename*=UTF-8''...
        for part in parts {
            let lower = part.lowercased()
            if lower.hasPrefix("filename*=") {
                let rawValue = String(part.dropFirst("filename*=".count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                if let range = rawValue.range(of: "''") {
                    let encoded = String(rawValue[range.upperBound...])
                    if let decoded = encoded.removingPercentEncoding, !decoded.isEmpty {
                        return decoded
                    }
                }
            }
        }
        for part in parts {
            let lower = part.lowercased()
            if lower.hasPrefix("filename=") {
                let rawValue = String(part.dropFirst("filename=".count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                if !rawValue.isEmpty { return rawValue }
            }
        }
        return nil
    }

    static func clean(_ name: String) -> String {
        let range = NSRange(name.startIndex..<name.endIndex, in: name)
        return zLibSuffixRegex.stringByReplacingMatches(in: name, range: range, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func sanitize(_ raw: String) -> String {
        let slashNormalized = raw.replacingOccurrences(of: "\\", with: "/")
        let base = (slashNormalized as NSString).lastPathComponent
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(base.unicodeScalars.count)
        for scalar in base.unicodeScalars {
            if isControlOrBidi(scalar) { continue }
            if scalar == "/" || scalar == ":" {
                scalars.append("_")
            } else {
                scalars.append(scalar)
            }
        }
        var result = String(scalars)
        for ch in ["<", ">", "\"", "|", "?", "*"] {
            result = result.replacingOccurrences(of: ch, with: "_")
        }
        result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        while result.hasSuffix(".") || result.hasSuffix(" ") {
            result.removeLast()
        }
        if result.isEmpty || result == "." || result == ".." || result == "/" {
            return "download"
        }
        let stem = (result as NSString).deletingPathExtension.uppercased()
        if windowsReserved.contains(stem) {
            result = "_" + result
        }
        return result
    }

    static func stripControlCharacters(_ string: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(string.unicodeScalars.count)
        for scalar in string.unicodeScalars {
            if CharacterSet.controlCharacters.contains(scalar) && scalar != "\n" && scalar != "\t" {
                continue
            }
            scalars.append(scalar)
        }
        return String(scalars)
    }

    private static func isControlOrBidi(_ scalar: Unicode.Scalar) -> Bool {
        if CharacterSet.controlCharacters.contains(scalar) { return true }
        switch scalar.value {
        case 0x200E, 0x200F, 0x061C, 0x202A...0x202E, 0x2066...0x2069:
            return true
        default:
            return false
        }
    }

    static func uniqueURL(in directory: URL, filename: String) -> URL {
        let candidate = directory.appendingPathComponent(filename)
        guard FileManager.default.fileExists(atPath: candidate.path) else { return candidate }
        let ext = candidate.pathExtension
        let stem = candidate.deletingPathExtension().lastPathComponent
        var index = 1
        while true {
            let nextName = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
            let next = directory.appendingPathComponent(nextName)
            if !FileManager.default.fileExists(atPath: next.path) { return next }
            index += 1
        }
    }
}

// MARK: - Loose JSON helpers

nonisolated enum ZLibraryJSON {
    static func stringValue(_ raw: Any?) -> String {
        guard let raw else { return "" }
        if let string = raw as? String {
            return ZLibraryFilename.stripControlCharacters(string)
        }
        if let number = raw as? NSNumber {
            // Distinguish Bool from numeric NSNumber.
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return number.boolValue ? "true" : "false"
            }
            return number.stringValue
        }
        return ""
    }

    static func intValue(_ raw: Any?) -> Int? {
        guard let raw else { return nil }
        if let number = raw as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return number.boolValue ? 1 : 0
            }
            return number.intValue
        }
        if let string = raw as? String {
            return Int(string.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    static func int64Value(_ raw: Any?) -> Int64 {
        guard let raw else { return 0 }
        if let number = raw as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return 0 }
            return number.int64Value
        }
        if let string = raw as? String {
            return Int64(string.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        }
        return 0
    }

    static func boolValue(_ raw: Any?) -> Bool {
        guard let raw else { return false }
        if let number = raw as? NSNumber {
            return number.boolValue
        }
        if let string = raw as? String {
            let lowered = string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return lowered == "true" || lowered == "1" || lowered == "yes"
        }
        return false
    }

    static func parseCategories(_ raw: Any?) -> [String] {
        guard let raw else { return [] }
        if let string = raw as? String {
            let cleaned = ZLibraryFilename.stripControlCharacters(string).trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? [] : [cleaned]
        }
        if let array = raw as? [Any] {
            var out: [String] = []
            for item in array {
                out.append(contentsOf: parseCategories(item))
            }
            return out
        }
        if let dict = raw as? [String: Any] {
            // Check single category object shapes first (`name`, `title`, `path`).
            for key in ["name", "title", "path"] {
                let value = stringValue(dict[key]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { return [value] }
            }
            // Live `/eapi/book/{id}/{hash}` returns an id->name map, e.g. `{"198": "Computers - Programming"}`.
            return dict.keys
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                .compactMap { key in
                    let value = stringValue(dict[key]).trimmingCharacters(in: .whitespacesAndNewlines)
                    return value.isEmpty ? nil : value
                }
        }
        return []
    }

    static func parseBook(_ dict: [String: Any], fallbackContentType: String = "book") -> ZLibraryBook? {
        let id = stringValue(dict["id"])
        let hash = stringValue(dict["hash"])
        let rawTitle = stringValue(dict["title"])
        let title = rawTitle.isEmpty ? "Untitled" : rawTitle
        let contentTypeRaw = stringValue(dict["content_type"])
        let identifier = stringValue(dict["identifier"])
        let isbn = [dict["isbn"], dict["isbn13"], dict["isbn10"]].map(stringValue).first { !$0.isEmpty } ?? ""
        let rawPages = stringValue(dict["pages"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let pages = (rawPages == "0") ? "" : rawPages
        let categories = parseCategories(dict["categories"] ?? dict["category"])

        return ZLibraryBook(
            contentType: contentTypeRaw.isEmpty ? fallbackContentType : contentTypeRaw,
            id: id,
            hash: hash,
            title: title,
            author: stringValue(dict["author"]),
            year: stringValue(dict["year"]),
            publisher: stringValue(dict["publisher"]),
            identifier: identifier,
            isbn: isbn,
            language: stringValue(dict["language"]),
            coverURL: stringValue(dict["cover"]),
            fileExtension: stringValue(dict["extension"]),
            filesize: int64Value(dict["filesize"]),
            filesizeString: stringValue(dict["filesizeString"]),
            href: stringValue(dict["href"]),
            dl: stringValue(dict["dl"]),
            description: stringValue(dict["description"]),
            pages: pages,
            interestScore: stringValue(dict["interestScore"]),
            qualityScore: stringValue(dict["qualityScore"]),
            edition: stringValue(dict["edition"]),
            series: stringValue(dict["series"]),
            volume: stringValue(dict["volume"]),
            categories: categories,
            md5: stringValue(dict["md5"]),
            kindleAvailable: boolValue(dict["kindleAvailable"])
        )
    }

    static func parseCommentsResponse(_ json: [String: Any]) -> ZLibraryCommentsResponse {
        let disabled = boolValue(json["commentsDisabled"])
        let rawList = json["comments"] as? [[String: Any]] ?? []
        let comments: [ZLibraryComment] = rawList.compactMap { dict in
            let id = stringValue(dict["id"])
            guard !id.isEmpty else { return nil }
            let rawParent = stringValue(dict["parent_id"]).trimmingCharacters(in: .whitespacesAndNewlines)
            let parentID = (rawParent.isEmpty || rawParent == "0") ? nil : rawParent
            let user = dict["user"] as? [String: Any]
            let rawName = stringValue(user?["name"]).trimmingCharacters(in: .whitespacesAndNewlines)
            let text = ZLibraryHTMLText.decodeEntities(stringValue(dict["text"]))
            return ZLibraryComment(
                id: id,
                parentID: parentID,
                userID: stringValue(dict["user_id"]),
                userName: rawName.isEmpty ? "Reader" : rawName,
                userAvatar: stringValue(user?["avatar"]),
                text: text,
                date: stringValue(dict["date"]),
                dateRelative: stringValue(dict["dateRelative"]),
                isPremium: boolValue(user?["isPremium"])
            )
        }
        return ZLibraryCommentsResponse(comments: comments, commentsDisabled: disabled)
    }

    static func parseProfile(_ user: [String: Any]) -> ZLibraryProfile {
        let today = intValue(user["downloads_today"]) ?? intValue(user["dailyDownloadsCount"]) ?? 0
        let limit = intValue(user["downloads_limit"]) ?? intValue(user["dailyDownloadLimit"])
        return ZLibraryProfile(
            id: stringValue(user["id"]),
            name: stringValue(user["name"]),
            email: stringValue(user["email"]),
            downloadsToday: today,
            downloadsLimit: limit ?? 0,
            quotaKnown: limit != nil
        )
    }
}

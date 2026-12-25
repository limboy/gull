import Foundation

/// Parses Netscape/Mozilla HTTP Cookie Files (ported from `heartleo/zlib`).
nonisolated enum ZLibraryCookieParser {
    private static let httpOnlyPrefix = "#HttpOnly_"

    static func parseNetscapeFile(at url: URL, targetDomain: String, now: Date = .now) throws -> [String: String] {
        let text = try String(contentsOf: url, encoding: .utf8)
        return try parseNetscape(text, targetDomain: targetDomain, now: now)
    }

    static func parseNetscape(_ content: String, targetDomain: String, now: Date = .now) throws -> [String: String] {
        guard let targetURL = ZLibraryDomainPolicy.parseHTTPSOrigin(targetDomain),
              let targetHost = targetURL.host?.lowercased()
        else {
            throw ZLibraryError.invalidDomain(targetDomain)
        }
        let targetIsHTTPS = targetURL.scheme?.lowercased() == "https"
        let nowTimestamp = Int64(now.timeIntervalSince1970)

        var sawHeader = false
        var cookies: [String: String] = [:]

        for rawLine in content.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(rawLine)
            if line.hasSuffix("\r") { line.removeLast() }
            if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }

            if line.hasPrefix(httpOnlyPrefix) {
                if !sawHeader {
                    throw ZLibraryError.invalidCookieFile("Cookie file is not in Netscape format (missing \"HTTP Cookie File\" header).")
                }
                line = String(line.dropFirst(httpOnlyPrefix.count))
            } else if line.hasPrefix("#") {
                if line.contains("HTTP Cookie File") {
                    sawHeader = true
                }
                continue
            } else if !sawHeader {
                throw ZLibraryError.invalidCookieFile("Cookie file is not in Netscape format (missing \"HTTP Cookie File\" header).")
            }

            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 7 else { continue }

            let rawDomain = fields[0].trimmingCharacters(in: .whitespaces)
            let includeSubdomains = fields[1].caseInsensitiveCompare("TRUE") == .orderedSame
            let path = fields[2].trimmingCharacters(in: .whitespaces)
            let secure = fields[3].caseInsensitiveCompare("TRUE") == .orderedSame
            guard let expiry = Int64(fields[4].trimmingCharacters(in: .whitespaces)) else { continue }
            let name = fields[5].trimmingCharacters(in: .whitespaces)
            let value = fields[6]

            guard !name.isEmpty else { continue }
            guard path.isEmpty || path == "/" else { continue }
            if secure && !targetIsHTTPS { continue }
            if expiry > 0 && expiry <= nowTimestamp { continue }
            guard domainMatches(cookieDomain: rawDomain, targetHost: targetHost, includeSubdomains: includeSubdomains) else {
                continue
            }
            cookies[name] = value
        }

        if !sawHeader {
            throw ZLibraryError.invalidCookieFile("Cookie file is not in Netscape format (missing \"HTTP Cookie File\" header).")
        }

        let userID = cookies["remix_userid"] ?? ""
        let userKey = cookies["remix_userkey"] ?? ""
        guard !userID.isEmpty, !userKey.isEmpty else {
            throw ZLibraryError.missingSessionCookies
        }
        return cookies
    }

    private static func domainMatches(cookieDomain rawDomain: String, targetHost: String, includeSubdomains: Bool) -> Bool {
        var domain = rawDomain.trimmingCharacters(in: .whitespaces).lowercased()
        while domain.hasPrefix(".") { domain.removeFirst() }
        while domain.hasSuffix(".") { domain.removeLast() }
        guard !domain.isEmpty else { return false }
        if targetHost == domain { return true }
        return includeSubdomains && targetHost.hasSuffix("." + domain)
    }
}

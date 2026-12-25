import Foundation
import Testing
@testable import Gull

@Suite struct ZLibraryDomainPolicyTests {
    @Test func acceptsAllowlistedHTTPSOrigins() {
        #expect(ZLibraryDomainPolicy.parseAllowedDomain("https://z-lib.gd")?.absoluteString == "https://z-lib.gd")
        #expect(ZLibraryDomainPolicy.parseAllowedDomain("https://Z-LIB.GD/")?.absoluteString == "https://z-lib.gd")
        #expect(ZLibraryDomainPolicy.parseAllowedDomain("https://single.z-library.sk.")?.absoluteString == "https://single.z-library.sk")
    }

    @Test func rejectsDisallowedOrMalformedOrigins() {
        #expect(ZLibraryDomainPolicy.parseAllowedDomain("http://z-lib.gd") == nil)
        #expect(ZLibraryDomainPolicy.parseAllowedDomain("https://evil.example") == nil)
        #expect(ZLibraryDomainPolicy.parseAllowedDomain("https://z-lib.gd:8443") == nil)
        #expect(ZLibraryDomainPolicy.parseAllowedDomain("https://user:pass@z-lib.gd") == nil)
        #expect(ZLibraryDomainPolicy.parseAllowedDomain("https://z-lib.gd/path") == nil)
        #expect(ZLibraryDomainPolicy.parseAllowedDomain("https://z-lib.gd?a=1") == nil)
        #expect(ZLibraryDomainPolicy.parseAllowedDomain("https://not-z-lib.gd") == nil)
    }

    @Test func acceptsVerifiedCustomMirrorExactHostOnly() {
        let mirrors = ["https://mirror.example.org"]
        #expect(ZLibraryDomainPolicy.parseAllowedDomain("https://mirror.example.org", customMirrors: mirrors)?.absoluteString == "https://mirror.example.org")
        #expect(ZLibraryDomainPolicy.parseAllowedDomain("https://sub.mirror.example.org", customMirrors: mirrors) == nil)
    }

    @Test func comparesOriginsStrictly() {
        let a = URL(string: "https://z-lib.gd/eapi/book/search")
        let b = URL(string: "https://Z-LIB.GD:443/eapi/book/1/abc/file")
        let c = URL(string: "https://cdn.example.com/file.epub")
        let d = URL(string: "http://z-lib.gd/file.epub")
        #expect(ZLibraryDomainPolicy.sameOrigin(a, b))
        #expect(!ZLibraryDomainPolicy.sameOrigin(a, c))
        #expect(!ZLibraryDomainPolicy.sameOrigin(a, d))
    }

    @Test func absolutizesLinks() {
        #expect(ZLibraryDomainPolicy.absolutizeURL(base: "https://z-lib.gd/", href: "/dl/123") == "https://z-lib.gd/dl/123")
        #expect(ZLibraryDomainPolicy.absolutizeURL(base: "https://z-lib.gd", href: "dl/123") == "https://z-lib.gd/dl/123")
        #expect(ZLibraryDomainPolicy.absolutizeURL(base: "https://z-lib.gd", href: "https://cdn.example/book.epub") == "https://cdn.example/book.epub")
        #expect(ZLibraryDomainPolicy.absolutizeURL(base: "https://z-lib.gd", href: "") == nil)
    }
}

@Suite struct ZLibraryCookieParserTests {
    private let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func parsesValidNetscapeFileIncludingHttpOnly() throws {
        let text = """
        # Netscape HTTP Cookie File
        # https://curl.se/docs/http-cookies.html

        #HttpOnly_.z-lib.gd\tTRUE\t/\tTRUE\t1800000000\tremix_userid\t12345
        z-lib.gd\tFALSE\t/\tTRUE\t0\tremix_userkey\tabcdef
        .z-lib.gd\tTRUE\t/\tTRUE\t1800000000\textra\tval1
        .z-lib.gd\tTRUE\t/\tTRUE\t1800000000\textra\tval2
        .z-lib.gd\tTRUE\t/other\tTRUE\t1800000000\tignored_path\tno
        .z-lib.gd\tTRUE\t/\tTRUE\t1600000000\tignored_expired\tno
        .evil.com\tTRUE\t/\tTRUE\t1800000000\tignored_host\tno
        """
        let cookies = try ZLibraryCookieParser.parseNetscape(text, targetDomain: "https://z-lib.gd", now: fixedNow)
        #expect(cookies["remix_userid"] == "12345")
        #expect(cookies["remix_userkey"] == "abcdef")
        #expect(cookies["extra"] == "val2")
        #expect(cookies["ignored_path"] == nil)
        #expect(cookies["ignored_expired"] == nil)
        #expect(cookies["ignored_host"] == nil)
    }

    @Test func rejectsMissingHeader() {
        let text = ".z-lib.gd\tTRUE\t/\tTRUE\t0\tremix_userid\t1\n.z-lib.gd\tTRUE\t/\tTRUE\t0\tremix_userkey\t2\n"
        #expect(throws: ZLibraryError.self) {
            _ = try ZLibraryCookieParser.parseNetscape(text, targetDomain: "https://z-lib.gd", now: fixedNow)
        }
    }

    @Test func rejectsMissingRemixCookies() {
        let text = """
        # Netscape HTTP Cookie File
        .z-lib.gd\tTRUE\t/\tTRUE\t0\tremix_userid\t12345
        """
        #expect(throws: ZLibraryError.missingSessionCookies) {
            _ = try ZLibraryCookieParser.parseNetscape(text, targetDomain: "https://z-lib.gd", now: fixedNow)
        }
    }

    @Test func rejectsNonMatchingSubdomainWhenFlagFalse() {
        let text = """
        # Netscape HTTP Cookie File
        .z-lib.gd\tFALSE\t/\tTRUE\t0\tremix_userid\t12345
        .z-lib.gd\tFALSE\t/\tTRUE\t0\tremix_userkey\tabc
        """
        #expect(throws: ZLibraryError.missingSessionCookies) {
            _ = try ZLibraryCookieParser.parseNetscape(text, targetDomain: "https://sub.z-lib.gd", now: fixedNow)
        }
    }
}

@Suite struct ZLibraryBotDetectionTests {
    @Test func detectsDiamWallStatuses() {
        #expect(ZLibraryBotDetection.isDiamWallStatus(513))
        #expect(ZLibraryBotDetection.isDiamWallStatus(517))
        #expect(!ZLibraryBotDetection.isDiamWallStatus(503))
    }

    @Test func detectsChallengePageAndDiamWallTitle() {
        let token = String(repeating: "a1b2", count: 10)
        let challenge = "<html><script>foo('\(token)','c_token=xyz')</script></html>"
        #expect(ZLibraryBotDetection.isChallengePage(challenge))
        #expect(ZLibraryBotDetection.isEAPIChallengeOrBotProtection(
            statusCode: 200,
            contentType: "text/html; charset=utf-8",
            body: Data(challenge.utf8)
        ))

        let titlePage = "<html><head><title>DiamWall Security Check</title></head></html>"
        #expect(ZLibraryBotDetection.isBotProtectionResponse(
            statusCode: 200,
            contentType: "text/html",
            body: Data(titlePage.utf8)
        ))
        #expect(!ZLibraryBotDetection.isBotProtectionResponse(
            statusCode: 200,
            contentType: "application/json",
            body: Data(titlePage.utf8)
        ))
    }

    @Test func explicitHTMLCheckDistinguishesEmptyContentType() {
        #expect(ZLibraryBotDetection.isHTMLContentType(nil))
        #expect(!ZLibraryBotDetection.isExplicitHTMLContentType(nil))
        #expect(ZLibraryBotDetection.isExplicitHTMLContentType("text/html; charset=utf-8"))
        #expect(!ZLibraryBotDetection.isExplicitHTMLContentType("application/epub+zip"))
    }
}

@Suite struct ZLibraryFilenameAndJSONTests {
    @Test func sanitizesAndCleansFilenames() {
        #expect(ZLibraryFilename.clean("Dune (Z-Library).epub") == "Dune.epub")
        #expect(ZLibraryFilename.clean("Dune (z-lib.org).pdf") == "Dune.pdf")
        #expect(ZLibraryFilename.sanitize("../../evil\\book:1?.epub") == "book_1_.epub")
        #expect(ZLibraryFilename.sanitize("CON.epub") == "_CON.epub")
        #expect(ZLibraryFilename.sanitize("a\u{202E}b.epub") == "ab.epub")
        #expect(ZLibraryFilename.sanitize("...") == "download")
    }

    @Test func parsesContentDisposition() {
        let ascii = #"attachment; filename="The Hobbit (Z-Library).epub""#
        #expect(ZLibraryFilename.parseContentDispositionFilename(ascii) == "The Hobbit (Z-Library).epub")
        let utf8 = "attachment; filename*=UTF-8''%E4%B8%89%E4%BD%93.epub"
        #expect(ZLibraryFilename.parseContentDispositionFilename(utf8) == "三体.epub")
    }

    @Test func parsesLooseBookAndProfileJSON() {
        let bookDict: [String: Any] = [
            "id": 98765,
            "hash": "abc123",
            "title": "Dune\u{0000}",
            "author": "Frank Herbert",
            "year": 1965,
            "extension": "EPUB",
            "filesize": "2048",
            "isbn13": 9780441172719,
        ]
        let book = ZLibraryJSON.parseBook(bookDict)
        #expect(book?.id == "98765")
        #expect(book?.hash == "abc123")
        #expect(book?.title == "Dune")
        #expect(book?.year == "1965")
        #expect(book?.filesize == 2048)
        #expect(book?.isbn == "9780441172719")
        #expect(book?.isSupportedByGull == true)
        #expect(book?.downloadEndpoint(domain: "https://z-lib.gd")?.absoluteString == "https://z-lib.gd/eapi/book/98765/abc123/file")

        let profile = ZLibraryJSON.parseProfile([
            "id": 42,
            "email": "u@example.com",
            "downloads_today": NSNull(),
            "dailyDownloadsCount": "3",
            "dailyDownloadLimit": 10,
        ])
        #expect(profile.id == "42")
        #expect(profile.downloadsToday == 3)
        #expect(profile.downloadsLimit == 10)
        #expect(profile.quotaKnown)
        #expect(profile.remaining == 7)
    }

    @Test func detectsSessionExpiryAndStripsCrossOriginRedirectHeaders() {
        #expect(ZLibraryClient.isSessionExpiredResponse(
            path: "/eapi/book/search",
            includeAuth: true,
            hasSavedUserKey: true,
            json: ["success": 0, "error": " Invalid credentials "]
        ))
        #expect(ZLibraryClient.isSessionExpiredResponse(
            path: "/eapi/user/profile",
            includeAuth: true,
            hasSavedUserKey: true,
            json: ["success": 0, "error": "Please login"]
        ))
        #expect(!ZLibraryClient.isSessionExpiredResponse(
            path: "/eapi/user/login",
            includeAuth: true,
            hasSavedUserKey: true,
            json: ["success": 0, "error": "Invalid credentials"]
        ))

        let origin = URL(string: "https://z-lib.gd/eapi/book/1/a/file")!
        let cdn = URL(string: "https://cdn.example.com/file.epub")!
        var getReq = URLRequest(url: cdn)
        getReq.setValue("1", forHTTPHeaderField: "remix-userid")
        getReq.setValue("k", forHTTPHeaderField: "remix-userkey")
        getReq.setValue("remix_userid=1", forHTTPHeaderField: "Cookie")

        var refused = false
        let stripped = ZLibraryClient.sanitizeRedirectRequest(
            originalURL: origin,
            originalMethod: "GET",
            originalHadBody: false,
            newRequest: getReq,
            onCrossOriginFormRedirect: { refused = true }
        )
        #expect(!refused)
        #expect(stripped?.value(forHTTPHeaderField: "remix-userid") == nil)
        #expect(stripped?.value(forHTTPHeaderField: "remix-userkey") == nil)
        #expect(stripped?.value(forHTTPHeaderField: "Cookie") == nil)

        var postRefused = false
        let blocked = ZLibraryClient.sanitizeRedirectRequest(
            originalURL: origin,
            originalMethod: "POST",
            originalHadBody: true,
            newRequest: getReq,
            onCrossOriginFormRedirect: { postRefused = true }
        )
        #expect(postRefused)
        #expect(blocked == nil)
    }

    @Test func parsesExtendedMetadataCategoriesScoresAndPages() {
        let bookDict: [String: Any] = [
            "id": 123,
            "hash": "def456",
            "title": "Narrow Gate",
            "pages": "0",
            "interestScore": "5.0",
            "qualityScore": "0.0",
            "edition": "2nd",
            "series": "Classics",
            "volume": "1",
            "md5": "abc123def",
            "categories": ["198": "Literature - Fiction", "12": "French"],
            "kindleAvailable": 1,
        ]
        let book = ZLibraryJSON.parseBook(bookDict)
        #expect(book?.pages == "")
        #expect(book?.displayRating == "5.0")
        #expect(book?.displayQuality == nil)
        #expect(book?.edition == "2nd")
        #expect(book?.series == "Classics")
        #expect(book?.volume == "1")
        #expect(book?.md5 == "abc123def")
        #expect(book?.kindleAvailable == true)
        #expect(book?.categories == ["French", "Literature - Fiction"])

        #expect(ZLibraryJSON.parseCategories(["name": "Programming"]) == ["Programming"])
        #expect(ZLibraryJSON.parseCategories(["Sci-Fi", ["title": "Space"]]) == ["Sci-Fi", "Space"])
        #expect(ZLibraryJSON.parseCategories("History") == ["History"])
    }

    @Test func decodesHTMLDescriptionsAndEntities() {
        let html = "<p>Hello &amp; <b>world</b>!&nbsp;&ldquo;Test&rdquo;</p><br/><p>Second &#x3C;line&#x3E;</p>"
        #expect(ZLibraryHTMLText.htmlToPlainText(html) == "Hello & world!\u{00A0}\u{201C}Test\u{201D}\n\nSecond <line>")
    }

    @Test func parsesAndThreadsComments() {
        let json: [String: Any] = [
            "success": 1,
            "commentsDisabled": false,
            "comments": [
                [
                    "id": 1,
                    "parent_id": NSNull(),
                    "user_id": 10,
                    "text": "Great &amp; helpful!",
                    "date": "2024-01-01 12:00:00",
                    "dateRelative": "2 years ago",
                    "user": ["name": "Alice", "avatar": "https://example.com/a.png", "isPremium": 1],
                ],
                [
                    "id": 2,
                    "parent_id": 1,
                    "user_id": 11,
                    "text": "Agreed",
                    "dateRelative": "1 year ago",
                    "user": ["name": "Bob"],
                ],
                [
                    "id": 3,
                    "parent_id": 999,
                    "user_id": 12,
                    "text": "Orphan reply",
                    "dateRelative": "3 months ago",
                    "user": ["name": "Carol"],
                ],
            ],
        ]
        let response = ZLibraryJSON.parseCommentsResponse(json)
        #expect(response.count == 3)
        #expect(!response.commentsDisabled)
        let threads = response.threads
        #expect(threads.count == 2)
        #expect(threads[0].comment.text == "Great & helpful!")
        #expect(threads[0].comment.userName == "Alice")
        #expect(threads[0].comment.isPremium)
        #expect(!threads[0].missingParent)
        #expect(threads[0].replies.map(\.id) == ["2"])
        #expect(threads[1].comment.id == "3")
        #expect(threads[1].missingParent)
    }

    @Test func persistsCredentialsWithOwnerOnlyPermissions() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gull-zlib-cred-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("zlibrary-session.json")

        let stored = ZLibraryStoredCredentials(
            email: "reader@example.com",
            password: "secret",
            session: ZLibrarySession(domain: "https://z-lib.gd", cookies: ["remix_userid": "1", "remix_userkey": "abc"])
        )
        #expect(ZLibraryCredentialsStore.save(stored, to: fileURL))
        #expect(ZLibraryCredentialsStore.load(from: fileURL) == stored)

        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)

        #expect(ZLibraryCredentialsStore.clear(at: fileURL))
        #expect(ZLibraryCredentialsStore.load(from: fileURL) == nil)
    }
}

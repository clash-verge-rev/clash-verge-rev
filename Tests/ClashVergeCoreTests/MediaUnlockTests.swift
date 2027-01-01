import XCTest
@testable import ClashVergeCore

final class UnlockMockURLProtocol: URLProtocol {
    struct Stub {
        let status: Int
        let body: Data
        let finalURL: URL?

        init(status: Int, body: String = "", finalURL: URL? = nil) {
            self.status = status
            self.body = Data(body.utf8)
            self.finalURL = finalURL
        }
    }

    private static let lock = NSLock()
    private static var handler: ((URLRequest) -> Result<Stub, Error>)?
    private static var recordedRequests: [URLRequest] = []

    static func setHandler(_ handler: @escaping (URLRequest) -> Result<Stub, Error>) {
        lock.lock()
        self.handler = handler
        recordedRequests = []
        lock.unlock()
    }

    static func reset() {
        lock.lock()
        handler = nil
        recordedRequests = []
        lock.unlock()
    }

    static var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UnlockMockURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.recordedRequests.append(request)
        let handler = Self.handler
        Self.lock.unlock()

        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        switch handler(request) {
        case .failure(let error):
            client?.urlProtocol(self, didFailWithError: error)
        case .success(let stub):
            let response = HTTPURLResponse(
                url: stub.finalURL ?? request.url ?? URL(string: "https://example.com")!,
                statusCode: stub.status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/html; charset=utf-8"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: stub.body)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

final class MediaUnlockTests: XCTestCase {
    override func setUp() {
        super.setUp()
        UnlockMockURLProtocol.reset()
    }

    override func tearDown() {
        UnlockMockURLProtocol.reset()
        super.tearDown()
    }

    // MARK: Providers

    func testBuiltInProvidersCoverageAndUniqueIDs() {
        let providers = MediaUnlockService.builtInProviders
        XCTAssertEqual(providers.count, 12)
        let ids = providers.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertEqual(
            Set(ids),
            ["netflix", "youtube", "disney_plus", "chatgpt", "claude", "gemini", "spotify", "tiktok", "bilibili", "bahamut", "prime_video", "muse"]
        )
        for provider in providers {
            XCTAssertFalse(provider.name.isEmpty, "Missing name for \(provider.id)")
            XCTAssertFalse(provider.systemImage.isEmpty, "Missing icon for \(provider.id)")
            XCTAssertEqual(provider.id, provider.id.lowercased())
        }
        let youtube = providers.first { $0.id == "youtube" }
        XCTAssertEqual(youtube?.name, "YouTube Premium")
    }

    // MARK: Pure classifiers

    func testTraceAndQuotedFieldParsing() {
        XCTAssertEqual(MediaUnlockService.parseTraceLocation("fl=abc\nh=chat.openai.com\nip=1.2.3.4\nts=123\nvisit_scheme=https\nloc=US\ntls=TLSv1.3"), "US")
        XCTAssertEqual(MediaUnlockService.parseTraceLocation("loc=jp\n"), "JP")
        XCTAssertNil(MediaUnlockService.parseTraceLocation("no location here"))
        XCTAssertNil(MediaUnlockService.parseTraceLocation("loc=\n"))

        XCTAssertEqual(MediaUnlockService.extractQuotedField(#"{"region":"US","x":1}"#, key: "region"), "US")
        XCTAssertEqual(MediaUnlockService.extractQuotedField(#"{"region" : "GB-CA" }"#, key: "region"), "GB-CA")
        XCTAssertNil(MediaUnlockService.extractQuotedField(#"{"region":123}"#, key: "region"))
        XCTAssertNil(MediaUnlockService.extractQuotedField(#"{"other":"US"}"#, key: "region"))
    }

    func testRestrictedStatusClassification() {
        XCTAssertEqual(MediaUnlockService.classifyRestrictedStatus(403), .no)
        XCTAssertEqual(MediaUnlockService.classifyRestrictedStatus(451), .no)
        XCTAssertEqual(MediaUnlockService.classifyRestrictedStatus(404), .failed)
        XCTAssertEqual(MediaUnlockService.classifyRestrictedStatus(500), .failed)
        XCTAssertNil(MediaUnlockService.classifyRestrictedStatus(200))
        XCTAssertNil(MediaUnlockService.classifyRestrictedStatus(204))
    }

    func testYouTubeVerdicts() {
        let available = MediaUnlockService.youtubePremiumVerdict(
            status: 200,
            body: #"<html><title>YouTube Premium</title><script>"GL":"GB"</script></html>"#
        )
        XCTAssertEqual(available.status, .yes)
        XCTAssertTrue(available.detail.contains("GB"))

        let blocked = MediaUnlockService.youtubePremiumVerdict(
            status: 200,
            body: #"<html><title>YouTube Premium</title><p>YouTube Premium is not available in your country</p><script>"GL":"CN"</script>"#
        )
        XCTAssertEqual(blocked.status, .no)
        XCTAssertTrue(blocked.detail.contains("CN"))

        let regionOnly = MediaUnlockService.youtubePremiumVerdict(
            status: 200,
            body: #"<span id="country-code">DE</span><div>ad-free</div>"#
        )
        XCTAssertEqual(regionOnly.status, .yes)
        XCTAssertTrue(regionOnly.detail.contains("DE"))

        let inconclusive = MediaUnlockService.youtubePremiumVerdict(status: 200, body: "<html>nothing useful</html>")
        XCTAssertEqual(inconclusive.status, .failed)

        let serverError = MediaUnlockService.youtubePremiumVerdict(status: 500, body: "YouTube Premium")
        XCTAssertEqual(serverError.status, .failed)
    }

    func testNetflixHelpers() {
        XCTAssertEqual(MediaUnlockService.netflixTitleVerdict(status1: 404, status2: 404), .originalsOnly)
        XCTAssertEqual(MediaUnlockService.netflixTitleVerdict(status1: 403, status2: 200), .no)
        XCTAssertEqual(MediaUnlockService.netflixTitleVerdict(status1: 200, status2: 404), .yes)
        XCTAssertEqual(MediaUnlockService.netflixTitleVerdict(status1: 301, status2: 404), .yes)
        XCTAssertEqual(MediaUnlockService.netflixTitleVerdict(status1: 500, status2: 500), .failed)

        let fastJSON = #"{"targets":[{"location":{"country":"JP"}}]}"#
        XCTAssertEqual(MediaUnlockService.fastCountry(from: Data(fastJSON.utf8)), "JP")
        XCTAssertNil(MediaUnlockService.fastCountry(from: Data("{}".utf8)))
        XCTAssertNil(MediaUnlockService.fastCountry(from: Data("not json".utf8)))

        XCTAssertEqual(MediaUnlockService.netflixRegion(from: URL(string: "https://www.netflix.com/us/title/80018499")), "US")
        XCTAssertNil(MediaUnlockService.netflixRegion(from: URL(string: "https://www.netflix.com/title/80018499")))
        XCTAssertNil(MediaUnlockService.netflixRegion(from: nil))
    }

    func testGeminiSpotifyTikTokBahamutClassifiers() {
        XCTAssertEqual(MediaUnlockService.geminiRegion(from: #"prefix,2,1,200,"USA",suffix"#), "USA")
        XCTAssertNil(MediaUnlockService.geminiRegion(from: #"prefix,2,1,200,"usa",suffix"#))
        XCTAssertNil(MediaUnlockService.geminiRegion(from: "no marker"))

        XCTAssertEqual(MediaUnlockService.spotifyVerdict(status: 403, body: ""), .no)
        XCTAssertEqual(MediaUnlockService.spotifyVerdict(status: 500, body: ""), .failed)
        XCTAssertEqual(MediaUnlockService.spotifyVerdict(status: 200, body: "Not available in your country"), .no)
        XCTAssertEqual(MediaUnlockService.spotifyVerdict(status: 200, body: "{\"countryCode\":\"US\"}"), .yes)

        let tiktokOK = MediaUnlockService.tiktokVerdict(status: 200, body: #"loc=US"#)
        XCTAssertEqual(tiktokOK.status, .yes)

        let tiktokRegion = MediaUnlockService.tiktokVerdict(status: 200, body: #"{"region":"US-CA"}"#)
        XCTAssertEqual(tiktokRegion.status, .yes)
        XCTAssertEqual(tiktokRegion.region, "US")

        let tiktokBlocked = MediaUnlockService.tiktokVerdict(status: 200, body: "Access Denied")
        XCTAssertEqual(tiktokBlocked.status, .no)

        let tiktok403 = MediaUnlockService.tiktokVerdict(status: 403, body: "")
        XCTAssertEqual(tiktok403.status, .no)

        XCTAssertEqual(MediaUnlockService.regionLabel("US"), "🇺🇸 US")
        XCTAssertEqual(MediaUnlockService.regionLabel("jp"), "🇯🇵 JP")
        XCTAssertEqual(MediaUnlockService.regionLabel("USA"), "USA")
        XCTAssertEqual(MediaUnlockService.regionLabel(""), "")
    }

    func testJSONRecursiveLookup() {
        let json: [String: Any] = [
            "outer": [
                "nested": [
                    ["unrelated": 1, "countryCode": "NL"],
                    ["inSupportedLocation": true],
                ],
            ],
        ]
        XCTAssertEqual(MediaUnlockService.findJSONString(json, key: "countryCode"), "NL")
        XCTAssertEqual(MediaUnlockService.findJSONBool(json, key: "inSupportedLocation"), true)
        XCTAssertNil(MediaUnlockService.findJSONString(json, key: "missing"))
        XCTAssertNil(MediaUnlockService.findJSONBool(json, key: "missing"))
    }

    // MARK: testCustom with URLProtocol mock

    func testCustomURLCheck() async {
        UnlockMockURLProtocol.setHandler { request in
            if request.url?.path == "/ok" {
                return .success(.init(status: 204))
            }
            if request.url?.path == "/redirect" {
                return .success(.init(status: 302))
            }
            if request.url?.path == "/missing" {
                return .success(.init(status: 404))
            }
            return .failure(URLError(.notConnectedToInternet))
        }
        let session = UnlockMockURLProtocol.makeSession()
        let service = MediaUnlockService(session: session)

        let ok = await service.testCustom(urlString: "https://example.com/ok")
        XCTAssertEqual(ok.providerID, "custom")
        XCTAssertEqual(ok.status, .yes)
        XCTAssertTrue(ok.detail.contains("204"))

        let redirect = await service.testCustom(urlString: "https://example.com/redirect")
        XCTAssertEqual(redirect.status, .yes)
        XCTAssertTrue(redirect.detail.contains("302"))

        let missing = await service.testCustom(urlString: "https://example.com/missing")
        XCTAssertEqual(missing.status, .failed)
        XCTAssertTrue(missing.detail.contains("404"))

        let offline = await service.testCustom(urlString: "https://example.com/offline")
        XCTAssertEqual(offline.status, .failedNetwork)

        let invalid = await service.testCustom(urlString: "not a url")
        XCTAssertEqual(invalid.status, .failed)
        XCTAssertEqual(invalid.providerID, "custom")

        let unknownScheme = await service.testCustom(urlString: "ftp://example.com/file")
        XCTAssertEqual(unknownScheme.status, .failed)
    }

    // MARK: Provider checks with URLProtocol mock

    func testProviderChecksUseSessionOverride() async {
        UnlockMockURLProtocol.setHandler { request in
            let url = request.url?.absoluteString ?? ""
            if url.contains("chat.openai.com/cdn-cgi/trace") {
                return .success(.init(status: 200, body: "loc=US\n"))
            }
            if url.contains("api.openai.com/compliance/cookie_requirements") {
                return .success(.init(status: 200, body: "{\"error\":\"unsupported_country\"}"))
            }
            if url.contains("youtube.com/premium") {
                return .success(.init(status: 200, body: "<title>YouTube Premium</title> \"GL\":\"GB\""))
            }
            if url.contains("claude.ai/cdn-cgi/trace") {
                return .success(.init(status: 200, body: "loc=CN\n"))
            }
            if url.contains("gemini.google.com") {
                return .success(.init(status: 200, body: ",2,1,200,\"RUS\",rest"))
            }
            if url.contains("api.bilibili.com") {
                return .success(.init(status: 200, body: #"{"code":0}"#))
            }
            if url.contains("primevideo.com") {
                return .success(.init(status: 200, body: #"{"currentTerritory":"JP"}"#))
            }
            if url.contains("muse.ai") {
                return .success(.init(status: 200, body: "ok", finalURL: URL(string: "https://auth.muse.ai/login")))
            }
            if url.contains("spotify.com") {
                return .success(.init(status: 200, body: #"{"countryCode":"SE"}"#))
            }
            return .success(.init(status: 403, body: "blocked"))
        }

        let session = UnlockMockURLProtocol.makeSession()
        let service = MediaUnlockService(session: UnlockMockURLProtocol.makeSession())

        let chatgpt = await service.test(providerID: "chatgpt", sessionOverride: session)
        XCTAssertEqual(chatgpt.providerID, "chatgpt")
        XCTAssertEqual(chatgpt.status, .no)
        XCTAssertTrue(chatgpt.detail.contains("US"))

        let youtube = await service.test(providerID: "youtube", sessionOverride: session)
        XCTAssertEqual(youtube.status, .yes)
        XCTAssertTrue(youtube.detail.contains("GB"))

        let claude = await service.test(providerID: "claude", sessionOverride: session)
        XCTAssertEqual(claude.status, .no)
        XCTAssertTrue(claude.detail.contains("CN"))

        let gemini = await service.test(providerID: "gemini", sessionOverride: session)
        XCTAssertEqual(gemini.status, .no)
        XCTAssertTrue(gemini.detail.contains("RUS"))

        let bilibili = await service.test(providerID: "bilibili", sessionOverride: session)
        XCTAssertEqual(bilibili.status, .yes)

        let prime = await service.test(providerID: "prime_video", sessionOverride: session)
        XCTAssertEqual(prime.status, .yes)
        XCTAssertTrue(prime.detail.contains("JP"))

        let muse = await service.test(providerID: "muse", sessionOverride: session)
        XCTAssertEqual(muse.status, .risky)

        let spotify = await service.test(providerID: "spotify", sessionOverride: session)
        XCTAssertEqual(spotify.status, .yes)
        XCTAssertTrue(spotify.detail.contains("SE"))

        let netflix = await service.test(providerID: "netflix", sessionOverride: session)
        XCTAssertEqual(netflix.status, .no)

        let unknown = await service.test(providerID: "nope", sessionOverride: session)
        XCTAssertEqual(unknown.status, .failed)
        XCTAssertTrue(unknown.detail.contains("Unknown provider"))
    }

    func testNetflixOriginalsOnlyPathWithMock() async {
        UnlockMockURLProtocol.setHandler { request in
            let url = request.url?.absoluteString ?? ""
            if url.contains("api.fast.com") {
                return .success(.init(status: 500))
            }
            if url.contains("/title/") {
                return .success(.init(status: 404))
            }
            return .success(.init(status: 200))
        }
        let session = UnlockMockURLProtocol.makeSession()
        let service = MediaUnlockService(session: session)
        let result = await service.test(providerID: "netflix")
        XCTAssertEqual(result.status, .originalsOnly)
    }

    func testTestAllReturnsEveryProviderInOrder() async {
        UnlockMockURLProtocol.setHandler { _ in
            .success(.init(status: 403, body: ""))
        }
        let session = UnlockMockURLProtocol.makeSession()
        let service = MediaUnlockService(session: session)

        let results = await service.testAll()
        XCTAssertEqual(results.count, MediaUnlockService.builtInProviders.count)
        XCTAssertEqual(results.map(\.providerID), MediaUnlockService.builtInProviders.map(\.id))
        XCTAssertTrue(results.allSatisfy { $0.status != .pending })
        XCTAssertFalse(results.contains { $0.testedAt.timeIntervalSince1970 < 0 })

        let netflix = results.first { $0.providerID == "netflix" }
        XCTAssertEqual(netflix?.status, .no)
        let disney = results.first { $0.providerID == "disney_plus" }
        XCTAssertEqual(disney?.status, .noDisney)
    }

    func testProviderNetworkFailureIsReportedNotThrown() async {
        UnlockMockURLProtocol.setHandler { _ in
            .failure(URLError(.cannotFindHost))
        }
        let session = UnlockMockURLProtocol.makeSession()
        let service = MediaUnlockService(session: session)
        let result = await service.test(providerID: "claude")
        XCTAssertEqual(result.status, .failedNetwork)
        XCTAssertEqual(result.providerID, "claude")
    }
}

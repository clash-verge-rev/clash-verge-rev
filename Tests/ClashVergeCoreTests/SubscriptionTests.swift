import Foundation
import XCTest
@testable import ClashVergeCore

private final class MockURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = MockURLProtocol.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class SubscriptionTests: XCTestCase {
    private let fallbackURL = URL(string: "https://example.com/fallback.yaml?token=1")!

    // MARK: Header metadata

    func testHeaderMetadataAndFilenameParsing() throws {
        let yaml = "# keep this comment\nproxies: []\n"
        let headers = [
            "Content-Disposition": "attachment; filename*=UTF-8''My%20Profile.yaml; filename=fallback.yaml",
            "X-Amz-Meta-Subscription-Userinfo": "upload=1; download=2.9; total=3; expire=4",
            "Profile-Update-Interval": "120",
            "Profile-Web-Page-Url": " https://example.com ",
        ]
        let result = try SubscriptionDecoder.decode(
            data: Data([0xEF, 0xBB, 0xBF] + Array(yaml.utf8)),
            headers: headers,
            url: fallbackURL
        )
        XCTAssertEqual(result.body, yaml)
        XCTAssertEqual(result.suggestedName, "My Profile.yaml")
        XCTAssertEqual(result.home, "https://example.com/")
        XCTAssertEqual(result.updateIntervalMinutes, 7200)
        XCTAssertEqual(result.extra, ProfileExtra(upload: 1, download: 2, total: 3, expire: 4))

        let direct = try SubscriptionDecoder.decode(
            data: Data("proxies: []".utf8),
            headers: [
                "subscription-userinfo": "upload=21679083060.1; download=5684389285.4; total=85899345920; expire=1800801383",
                "PROFILE-WEB-PAGE-URL": "http://example.org/home?x=1",
            ],
            url: fallbackURL
        )
        XCTAssertEqual(direct.extra?.upload, 21679083060)
        XCTAssertEqual(direct.extra?.download, 5684389285)
        XCTAssertEqual(direct.extra?.total, 85899345920)
        XCTAssertEqual(direct.extra?.expire, 1800801383)
        XCTAssertEqual(direct.home, "http://example.org/home?x=1")
        XCTAssertEqual(direct.suggestedName, "fallback.yaml")
    }

    func testInvalidAndOverflowingMetadataIsIgnored() throws {
        let url = URL(string: "https://example.com/My%20Profile.yaml?token=value")!
        let result = try SubscriptionDecoder.decode(
            data: Data("proxies: []".utf8),
            headers: [
                "profile-update-interval": "99999999999999999999999999999999999999",
                "profile-web-page-url": "ftp://example.com/page",
            ],
            url: url
        )
        XCTAssertNil(result.updateIntervalMinutes)
        XCTAssertNil(result.home)
        XCTAssertEqual(result.suggestedName, "My Profile.yaml")
        XCTAssertNil(result.extra)

        let negative = try SubscriptionDecoder.decode(
            data: Data("proxies: []".utf8),
            headers: ["profile-update-interval": "-5"],
            url: url
        )
        XCTAssertNil(negative.updateIntervalMinutes)
    }

    func testContentDispositionVariantsAndURLFallback() throws {
        let url = URL(string: "https://example.invalid/sub.yaml#my/notes")!
        let cases: [(String, String?)] = [
            ("attachment; FileName=\"My; \\\"Work\\\".yaml\"", "My; \"Work\".yaml"),
            ("attachment; filename*=UTF-8'en'Work%27%27s.yaml", "Work''s.yaml"),
            ("attachment", "sub.yaml"),
            ("attachment; filename*=UTF-8''%FF; filename=valid.yaml", "valid.yaml"),
            ("attachment; filename*=UTF-8''", "sub.yaml"),
            ("attachment; filename=", "sub.yaml"),
        ]
        for (disposition, expected) in cases {
            let result = try SubscriptionDecoder.decode(
                data: Data("proxies: []".utf8),
                headers: ["content-disposition": disposition],
                url: url
            )
            XCTAssertEqual(result.suggestedName, expected, "disposition: \(disposition)")
        }

        let root = URL(string: "https://example.com/")!
        let rootResult = try SubscriptionDecoder.decode(data: Data("proxies: []".utf8), headers: [:], url: root)
        XCTAssertNil(rootResult.suggestedName)
    }

    // MARK: Body decoding

    func testDecodesYAMLBodyAndKeepsComments() throws {
        let text = "# keep this comment\nproxy-providers: {}\n"
        let result = try SubscriptionDecoder.decode(data: Data(text.utf8), headers: [:], url: fallbackURL)
        XCTAssertEqual(result.body, text)

        let flow = "{\"proxies\": [], \"rules\": [\"MATCH,DIRECT\"]}"
        let flowResult = try SubscriptionDecoder.decode(data: Data(flow.utf8), headers: [:], url: fallbackURL)
        XCTAssertEqual(flowResult.body, flow)
    }

    func testDecodesBase64YAMLStandardURLSafeWhitespaceAndMissingPadding() throws {
        let body = "proxies:\n  - name: a\n    type: ss\n    server: 1.2.3.4\n    port: 443\n    cipher: aes-128-gcm\n    password: x\n"

        let standard = Data(body.utf8).base64EncodedString()
        let standardResult = try SubscriptionDecoder.decode(data: Data(standard.utf8), headers: [:], url: fallbackURL)
        XCTAssertEqual(standardResult.body, body)

        let urlSafe = standard
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let spaced = urlSafe.enumerated().map { index, character in
            index > 0 && index % 20 == 0 ? "\n" + String(character) : String(character)
        }.joined()
        let urlSafeResult = try SubscriptionDecoder.decode(data: Data(spaced.utf8), headers: [:], url: fallbackURL)
        XCTAssertEqual(urlSafeResult.body, body)
    }

    func testDecodesProxyURIListFromBase64AndPlaintext() throws {
        let vmessJSON = """
        {"v":"2","ps":"vmess node","add":"v.example.com","port":"443","id":"11111111-1111-1111-1111-111111111111","aid":"0","scy":"auto","net":"ws","host":"cdn.example.com","path":"/ws","tls":"tls","sni":"sni.example.com"}
        """
        let ssUser = Data("aes-256-gcm:secret".utf8).base64EncodedString()
        let uris = """
        ss://\(ssUser)@1.1.1.1:443#SS%20Node
        vmess://\(urlSafeBase64(Data(vmessJSON.utf8)))#VMess%20Node
        vless://22222222-2222-2222-2222-222222222222@vless.example.com:443?encryption=none&security=tls&sni=sni.example.com&type=ws&host=cdn.example.com&path=%2Fws&flow=xtls-rprx-vision#VLESS%20Node
        trojan://pass@trojan.example.com:443?sni=t.example.com&type=ws&path=%2Fws&host=h.example.com&allowInsecure=1#Trojan%20Node
        hysteria2://auth@hy.example.com:8443?sni=hy.sni&insecure=1&obfs=salamander&obfs-password=op&alpn=h3#HY2%20Node
        hy2://auth2@hy2.example.com:8443#HY2%20Alias
        tuic://uuid-1:pw@tuic.example.com:443?congestion_control=bbr&alpn=h3&sni=t.sni&allow_insecure=1#TUIC%20Node
        socks5://user:pass@socks.example.com:1080#SOCKS%20Node
        http://user:pass@proxy.example.com:8080#HTTP%20Node
        https://user:pass@secure.example.com:8443#HTTPS%20Node
        wireguard://privkey@wg.example.com:51820?publickey=pubkey&address=10.0.0.2/32&mtu=1420&reserved=1,2,3#WG%20Node
        ss://\(ssUser)@1.1.1.1:443#SS%20Node
        https://example.com/subscription/path?token=secret
        """

        let encoded = Data(uris.utf8).base64EncodedString()
        let result = try SubscriptionDecoder.decode(data: Data(encoded.utf8), headers: [:], url: fallbackURL)
        let parsed = try YAMLValue.parse(result.body)
        let proxies = try XCTUnwrap(parsed.objectValue?["proxies"]?.arrayValue)
        XCTAssertEqual(proxies.count, 12)

        func proxy(_ index: Int) throws -> [String: YAMLValue] {
            try XCTUnwrap(proxies[index].objectValue)
        }

        let ss = try proxy(0)
        XCTAssertEqual(ss["type"]?.stringValue, "ss")
        XCTAssertEqual(ss["name"]?.stringValue, "SS Node")
        XCTAssertEqual(ss["server"]?.stringValue, "1.1.1.1")
        XCTAssertEqual(ss["port"]?.intValue, 443)
        XCTAssertEqual(ss["cipher"]?.stringValue, "aes-256-gcm")
        XCTAssertEqual(ss["password"]?.stringValue, "secret")

        let vmess = try proxy(1)
        XCTAssertEqual(vmess["type"]?.stringValue, "vmess")
        XCTAssertEqual(vmess["name"]?.stringValue, "VMess Node")
        XCTAssertEqual(vmess["uuid"]?.stringValue, "11111111-1111-1111-1111-111111111111")
        XCTAssertEqual(vmess["alterId"]?.intValue, 0)
        XCTAssertEqual(vmess["cipher"]?.stringValue, "auto")
        XCTAssertEqual(vmess["tls"]?.boolValue, true)
        XCTAssertEqual(vmess["sni"]?.stringValue, "sni.example.com")
        XCTAssertEqual(vmess["network"]?.stringValue, "ws")
        XCTAssertEqual(vmess["ws-opts"]?.objectValue?["path"]?.stringValue, "/ws")
        XCTAssertEqual(vmess["ws-opts"]?.objectValue?["headers"]?.objectValue?["Host"]?.stringValue, "cdn.example.com")

        let vless = try proxy(2)
        XCTAssertEqual(vless["type"]?.stringValue, "vless")
        XCTAssertEqual(vless["uuid"]?.stringValue, "22222222-2222-2222-2222-222222222222")
        XCTAssertEqual(vless["flow"]?.stringValue, "xtls-rprx-vision")
        XCTAssertEqual(vless["tls"]?.boolValue, true)
        XCTAssertEqual(vless["sni"]?.stringValue, "sni.example.com")
        XCTAssertEqual(vless["network"]?.stringValue, "ws")
        XCTAssertEqual(vless["ws-opts"]?.objectValue?["path"]?.stringValue, "/ws")
        XCTAssertEqual(vless["ws-opts"]?.objectValue?["headers"]?.objectValue?["Host"]?.stringValue, "cdn.example.com")

        let trojan = try proxy(3)
        XCTAssertEqual(trojan["type"]?.stringValue, "trojan")
        XCTAssertEqual(trojan["password"]?.stringValue, "pass")
        XCTAssertEqual(trojan["sni"]?.stringValue, "t.example.com")
        XCTAssertEqual(trojan["skip-cert-verify"]?.boolValue, true)
        XCTAssertEqual(trojan["ws-opts"]?.objectValue?["path"]?.stringValue, "/ws")
        XCTAssertEqual(trojan["ws-opts"]?.objectValue?["headers"]?.objectValue?["Host"]?.stringValue, "h.example.com")

        let hy2 = try proxy(4)
        XCTAssertEqual(hy2["type"]?.stringValue, "hysteria2")
        XCTAssertEqual(hy2["name"]?.stringValue, "HY2 Node")
        XCTAssertEqual(hy2["password"]?.stringValue, "auth")
        XCTAssertEqual(hy2["sni"]?.stringValue, "hy.sni")
        XCTAssertEqual(hy2["skip-cert-verify"]?.boolValue, true)
        XCTAssertEqual(hy2["obfs"]?.stringValue, "salamander")
        XCTAssertEqual(hy2["obfs-password"]?.stringValue, "op")
        XCTAssertEqual(hy2["alpn"]?.arrayValue?.compactMap(\.stringValue), ["h3"])
        XCTAssertEqual(try proxy(5)["type"]?.stringValue, "hysteria2")

        let tuic = try proxy(6)
        XCTAssertEqual(tuic["type"]?.stringValue, "tuic")
        XCTAssertEqual(tuic["uuid"]?.stringValue, "uuid-1")
        XCTAssertEqual(tuic["password"]?.stringValue, "pw")
        XCTAssertEqual(tuic["congestion-controller"]?.stringValue, "bbr")
        XCTAssertEqual(tuic["udp-relay-mode"]?.stringValue, nil)
        XCTAssertEqual(tuic["sni"]?.stringValue, "t.sni")
        XCTAssertEqual(tuic["skip-cert-verify"]?.boolValue, true)

        let socks = try proxy(7)
        XCTAssertEqual(socks["type"]?.stringValue, "socks5")
        XCTAssertEqual(socks["username"]?.stringValue, "user")
        XCTAssertEqual(socks["password"]?.stringValue, "pass")

        let http = try proxy(8)
        XCTAssertEqual(http["type"]?.stringValue, "http")
        XCTAssertEqual(http["username"]?.stringValue, "user")
        XCTAssertEqual(http["port"]?.intValue, 8080)
        XCTAssertEqual(http["tls"]?.boolValue, nil)

        let https = try proxy(9)
        XCTAssertEqual(https["type"]?.stringValue, "http")
        XCTAssertEqual(https["tls"]?.boolValue, true)
        XCTAssertEqual(https["port"]?.intValue, 8443)

        let wireguard = try proxy(10)
        XCTAssertEqual(wireguard["type"]?.stringValue, "wireguard")
        XCTAssertEqual(wireguard["private-key"]?.stringValue, "privkey")
        XCTAssertEqual(wireguard["public-key"]?.stringValue, "pubkey")
        XCTAssertEqual(wireguard["ip"]?.stringValue, "10.0.0.2/32")
        XCTAssertEqual(wireguard["mtu"]?.intValue, 1420)
        XCTAssertEqual(wireguard["reserved"]?.arrayValue?.compactMap(\.intValue), [1, 2, 3])

        // Duplicate names are deduplicated.
        let plainPlain = "ss://\(ssUser)@1.1.1.1:443#SS%20Node\nss://\(ssUser)@1.1.1.1:443#SS%20Node\n"
        let plainResult = try SubscriptionDecoder.decode(data: Data(plainPlain.utf8), headers: [:], url: fallbackURL)
        let plainParsed = try YAMLValue.parse(plainResult.body)
        let names = plainParsed.objectValue?["proxies"]?.arrayValue?.compactMap { $0.objectValue?["name"]?.stringValue }
        XCTAssertEqual(names, ["SS Node", "SS Node 2"])
    }

    func testDecodesAdditionalURIForms() throws {
        let ssUser = Data("chacha20-ietf-poly1305:pw".utf8).base64EncodedString()
        let legacySS = Data("aes-128-gcm:legacy@2.2.2.2:443".utf8).base64EncodedString()
        let pluginSS = "ss://\(ssUser)@3.3.3.3:443/?plugin=obfs-local%3Bobfs%3Dhttp%3Bobfs-host%3Dobfs.example#Plugin"
        let vmessJSON = "{\"add\":\"v.example.com\",\"port\":443,\"id\":\"uuid\",\"aid\":0,\"net\":\"grpc\",\"path\":\"svc\",\"tls\":\"tls\"}"
        let vmess = "vmess://\(urlSafeBase64(Data(vmessJSON.utf8)))"
        let vlessReality = "vless://uuid@r.example.com:443?security=reality&pbk=public-key&sid=abcd&fp=chrome&flow=xtls-rprx-vision&sni=example.com#Reality"
        let vlessGrpc = "vless://uuid@g.example.com:443?security=tls&type=grpc&serviceName=my-service&sni=g.example.com#GRPC"
        let ssrPassword = urlSafeBase64(Data("ssr-pass".utf8))
        let ssrRemarks = urlSafeBase64(Data("SSR Node".utf8))
        let ssrObfs = urlSafeBase64(Data("obfs.example".utf8))
        let ssrMain = "ssr.example.com:443:origin:aes-128-gcm:plain:\(ssrPassword)/?remarks=\(ssrRemarks)&obfsparam=\(ssrObfs)"
        let ssr = "ssr://\(urlSafeBase64(Data(ssrMain.utf8)))"
        let text = [
            "ss://\(legacySS)#Legacy%20SS",
            pluginSS,
            vmess,
            vlessReality,
            vlessGrpc,
            ssr,
            "ftp://unsupported.example.com/x",
        ].joined(separator: "\n")

        let result = try SubscriptionDecoder.decode(data: Data(Data(text.utf8).base64EncodedString().utf8), headers: [:], url: fallbackURL)
        let proxies = try XCTUnwrap(try YAMLValue.parse(result.body).objectValue?["proxies"]?.arrayValue)
        XCTAssertEqual(proxies.count, 6)

        let legacy = try XCTUnwrap(proxies[0].objectValue)
        XCTAssertEqual(legacy["name"]?.stringValue, "Legacy SS")
        XCTAssertEqual(legacy["server"]?.stringValue, "2.2.2.2")
        XCTAssertEqual(legacy["cipher"]?.stringValue, "aes-128-gcm")
        XCTAssertEqual(legacy["password"]?.stringValue, "legacy")

        let plugin = try XCTUnwrap(proxies[1].objectValue)
        XCTAssertEqual(plugin["plugin"]?.stringValue, "obfs")
        XCTAssertEqual(plugin["plugin-opts"]?.objectValue?["mode"]?.stringValue, "http")
        XCTAssertEqual(plugin["plugin-opts"]?.objectValue?["host"]?.stringValue, "obfs.example")

        let vmessProxy = try XCTUnwrap(proxies[2].objectValue)
        XCTAssertEqual(vmessProxy["network"]?.stringValue, "grpc")
        XCTAssertEqual(vmessProxy["grpc-opts"]?.objectValue?["grpc-service-name"]?.stringValue, "svc")
        XCTAssertEqual(vmessProxy["tls"]?.boolValue, true)

        let reality = try XCTUnwrap(proxies[3].objectValue)
        XCTAssertEqual(reality["reality-opts"]?.objectValue?["public-key"]?.stringValue, "public-key")
        XCTAssertEqual(reality["reality-opts"]?.objectValue?["short-id"]?.stringValue, "abcd")
        XCTAssertEqual(reality["client-fingerprint"]?.stringValue, "chrome")

        let grpc = try XCTUnwrap(proxies[4].objectValue)
        XCTAssertEqual(grpc["network"]?.stringValue, "grpc")
        XCTAssertEqual(grpc["grpc-opts"]?.objectValue?["grpc-service-name"]?.stringValue, "my-service")

        let ssrProxy = try XCTUnwrap(proxies[5].objectValue)
        XCTAssertEqual(ssrProxy["type"]?.stringValue, "ssr")
        XCTAssertEqual(ssrProxy["name"]?.stringValue, "SSR Node")
        XCTAssertEqual(ssrProxy["server"]?.stringValue, "ssr.example.com")
        XCTAssertEqual(ssrProxy["port"]?.intValue, 443)
        XCTAssertEqual(ssrProxy["cipher"]?.stringValue, "aes-128-gcm")
        XCTAssertEqual(ssrProxy["password"]?.stringValue, "ssr-pass")
        XCTAssertEqual(ssrProxy["protocol"]?.stringValue, "origin")
        XCTAssertEqual(ssrProxy["obfs"]?.stringValue, "plain")
        XCTAssertEqual(ssrProxy["obfs-param"]?.stringValue, "obfs.example")
    }

    // MARK: Errors

    func testDecodeErrorCases() {
        func assertError(_ expected: SubscriptionError, data: Data, headers: [String: String] = [:], file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertThrowsError(try SubscriptionDecoder.decode(data: data, headers: headers, url: fallbackURL), file: file, line: line) { error in
                XCTAssertEqual(error as? SubscriptionError, expected, file: file, line: line)
            }
        }
        assertError(.empty, data: Data())
        assertError(.empty, data: Data("   \n\t ".utf8))
        assertError(.unsupportedContent, data: Data([0xFF, 0xFE, 0xFD]))
        assertError(.unsupportedContent, data: Data("just random text".utf8))
        assertError(.unsupportedContent, data: Data(Data("not yaml or uris".utf8).base64EncodedString().utf8))
        assertError(.empty, data: Data(Data("   \n".utf8).base64EncodedString().utf8))
        assertError(.unsupportedContent, data: Data("https://example.com/subscription/path?token=secret".utf8))
        assertError(.unsupportedContent, data: Data(Data("ftp://example.com/x\n".utf8).base64EncodedString().utf8))
    }

    func testNormalizeURL() {
        XCTAssertEqual(
            SubscriptionDecoder.normalize(urlString: "https://example.com/a%26b&x=%2B+y&x=a%20b#part")?.absoluteString,
            "https://example.com/a%26b?x=%2B+y&x=a+b#part"
        )
        let withQuery = SubscriptionDecoder.normalize(urlString: "https://example.com/a&b?x=1#part")
        XCTAssertEqual(withQuery?.query, "x=1")
        XCTAssertEqual(withQuery?.fragment, "part")
        XCTAssertEqual(SubscriptionDecoder.normalize(urlString: "  http://example.com/sub  ")?.absoluteString, "http://example.com/sub")
        XCTAssertNil(SubscriptionDecoder.normalize(urlString: ""))
        XCTAssertNil(SubscriptionDecoder.normalize(urlString: "not a url"))
        XCTAssertNil(SubscriptionDecoder.normalize(urlString: "ftp://example.com/x"))
        XCTAssertNil(SubscriptionDecoder.normalize(urlString: "https://example.com:bad/x"))
        XCTAssertNil(SubscriptionDecoder.normalize(urlString: "https:///nohost"))
    }

    // MARK: Fetcher with mocked URLSession

    func testFetcherSuccessAndHeadersWithMockSession() async throws {
        var captured: URLRequest?
        MockURLProtocol.handler = { request in
            captured = request
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Disposition": "attachment; filename=remote.yaml",
                    "Profile-Update-Interval": "30",
                    "Profile-Web-Page-Url": "https://example.invalid/",
                    "Subscription-Userinfo": "upload=1; download=2; total=3; expire=4",
                ]
            )!
            return (response, Data("proxies: []\n".utf8))
        }
        defer { MockURLProtocol.handler = nil }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let fetcher = SubscriptionFetcher(session: session)

        var option = ProfileOption()
        option.userAgent = "CustomUA/1.0"
        option.timeoutSeconds = 5
        let result = try await fetcher.fetch(urlString: "https://example.com/sub", option: option)
        XCTAssertEqual(result.body, "proxies: []\n")
        XCTAssertEqual(result.suggestedName, "remote.yaml")
        XCTAssertEqual(result.updateIntervalMinutes, 1800)
        XCTAssertEqual(result.home, "https://example.invalid/")
        XCTAssertEqual(result.extra, ProfileExtra(upload: 1, download: 2, total: 3, expire: 4))
        XCTAssertEqual(captured?.value(forHTTPHeaderField: "User-Agent"), "CustomUA/1.0")
        XCTAssertEqual(captured?.url?.absoluteString, "https://example.com/sub")
    }

    func testFetcherDefaultUserAgentAndErrorMapping() async throws {
        var capturedUserAgent: String?
        MockURLProtocol.handler = { request in
            capturedUserAgent = request.value(forHTTPHeaderField: "User-Agent")
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data("proxies: []".utf8))
        }
        defer { MockURLProtocol.handler = nil }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let fetcher = SubscriptionFetcher(session: session)

        let result = try await fetcher.fetch(urlString: "https://example.com/sub")
        XCTAssertEqual(result.body, "proxies: []")
        XCTAssertTrue(capturedUserAgent?.hasPrefix("ClashVerge/") ?? false)

        do {
            _ = try await fetcher.fetch(urlString: "not a url")
            XCTFail("Expected invalidURL")
        } catch let error as SubscriptionError {
            XCTAssertEqual(error, .invalidURL)
        }

        MockURLProtocol.handler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }
        do {
            _ = try await fetcher.fetch(urlString: "https://example.com/missing")
            XCTFail("Expected httpStatus")
        } catch let error as SubscriptionError {
            XCTAssertEqual(error, .httpStatus(404))
        }

        MockURLProtocol.handler = { _ in
            throw URLError(.notConnectedToInternet)
        }
        do {
            _ = try await fetcher.fetch(urlString: "https://example.com/offline")
            XCTFail("Expected network error")
        } catch let error as SubscriptionError {
            guard case .network(let message) = error else {
                XCTFail("Expected network error, got \(error)")
                return
            }
            XCTAssertFalse(message.isEmpty)
        }
    }
}

private func urlSafeBase64(_ data: Data) -> String {
    data.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

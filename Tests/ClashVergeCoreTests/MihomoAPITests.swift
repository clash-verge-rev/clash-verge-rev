import XCTest
@testable import ClashVergeCore

final class MihomoMockURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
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

final class MihomoAPITests: XCTestCase {
    private func makeAPI(secret: String = "s3cret") -> (MihomoAPI, URLSession) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MihomoMockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        return (MihomoAPI(host: "127.0.0.1", port: 9097, secret: secret, session: session), session)
    }

    private func response(_ request: URLRequest, status: Int = 200, body: String = "{}") -> (HTTPURLResponse, Data) {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        return (response, Data(body.utf8))
    }

    override func tearDown() {
        MihomoMockURLProtocol.handler = nil
        super.tearDown()
    }

    private static func bodyData(of request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }

    func testVersionRequestCarriesBearerSecret() async throws {
        var seen: URLRequest?
        MihomoMockURLProtocol.handler = { request in
            seen = request
            return self.response(request, body: #"{"version":"v1.19.0","meta":true}"#)
        }
        let (api, session) = makeAPI()
        defer { session.invalidateAndCancel() }
        let version = try await api.version()
        XCTAssertEqual(version.version, "v1.19.0")
        XCTAssertEqual(version.meta, true)
        XCTAssertEqual(seen?.httpMethod, "GET")
        XCTAssertEqual(seen?.url?.path, "/version")
        XCTAssertEqual(seen?.value(forHTTPHeaderField: "Authorization"), "Bearer s3cret")
    }

    func testUnauthorizedMapsToAuthError() async {
        MihomoMockURLProtocol.handler = { request in self.response(request, status: 401, body: "") }
        let (api, session) = makeAPI()
        defer { session.invalidateAndCancel() }
        do {
            _ = try await api.version()
            XCTFail("expected unauthorized")
        } catch let error as MihomoAPIError {
            XCTAssertEqual(error, .unauthorized)
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    func testSelectProxyEncodesGroupNameAndBody() async throws {
        var seen: URLRequest?
        MihomoMockURLProtocol.handler = { request in
            seen = request
            return self.response(request, status: 204, body: "")
        }
        let (api, session) = makeAPI()
        defer { session.invalidateAndCancel() }
        try await api.selectProxy(group: "Proxy Group/α", name: "Node #1")
        let url = try XCTUnwrap(seen?.url)
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.percentEncodedPath, "/proxies/Proxy%20Group%2F%CE%B1")
        XCTAssertEqual(seen?.httpMethod, "PUT")
        let body = try XCTUnwrap(Self.bodyData(of: try XCTUnwrap(seen)))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
        XCTAssertEqual(object["name"], "Node #1")
    }

    func testDelayTimeoutMapsToTimeoutError() async {
        MihomoMockURLProtocol.handler = { request in self.response(request, status: 504, body: #"{"message":"Timeout"}"#) }
        let (api, session) = makeAPI()
        defer { session.invalidateAndCancel() }
        do {
            _ = try await api.delay(for: "Node", url: "https://example.com", timeout: 2000)
            XCTFail("expected timeout")
        } catch let error as MihomoAPIError {
            XCTAssertTrue(error.isTimeout)
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    func testDelayAndGroupDelayParsing() async throws {
        MihomoMockURLProtocol.handler = { request in
            if request.url?.path.contains("/group/") == true {
                return self.response(request, body: #"{"delay":{"A":42,"B":128}}"#)
            }
            return self.response(request, body: #"{"delay":73}"#)
        }
        let (api, session) = makeAPI()
        defer { session.invalidateAndCancel() }
        let delay = try await api.delay(for: "A", url: "https://example.com", timeout: 3000)
        XCTAssertEqual(delay, 73)
        let group = try await api.groupDelay(group: "Proxy", url: "https://example.com", timeout: 3000)
        XCTAssertEqual(group["A"], 42)
        XCTAssertEqual(group["B"], 128)
    }

    func testProxiesAndConnectionsDecoding() async throws {
        MihomoMockURLProtocol.handler = { request in
            switch request.url?.path {
            case "/proxies":
                return self.response(request, body: #"{"proxies":{"GLOBAL":{"name":"GLOBAL","type":"Selector","now":"Auto","all":["Auto","DIRECT"],"hidden":false},"Auto":{"name":"Auto","type":"URLTest","now":"Node A","all":["Node A","Node B"],"history":[{"delay":0},{"delay":88}]},"Node A":{"name":"Node A","type":"Shadowsocks","history":[{"delay":120}]}}}"#)
            case "/connections":
                return self.response(request, body: #"{"downloadTotal":1000,"uploadTotal":200,"connections":[{"id":"c1","metadata":{"network":"tcp","type":"HTTP","host":"example.com","destinationIP":"93.184.216.34","destinationPort":"443","sourceIP":"127.0.0.1","sourcePort":"50000","process":"Safari"},"upload":10,"download":20,"start":"2026-01-01T10:00:00.000Z","chains":["Node A","Auto"],"rule":"DomainSuffix","rulePayload":"example.com"}]}"#)
            case "/rules":
                return self.response(request, body: #"{"rules":[{"type":"DomainSuffix","payload":"example.com","proxy":"Auto","size":-1}]}"#)
            case "/providers/proxies":
                return self.response(request, body: #"{"providers":{"default":{"name":"default","vehicleType":"HTTP","testUrl":"https://example.com","updatedAt":"2026-01-01T00:00:00Z","proxies":[{"name":"Node A","type":"Shadowsocks"}]}}}"#)
            default:
                return self.response(request, status: 404, body: #"{"message":"not found"}"#)
            }
        }
        let (api, session) = makeAPI()
        defer { session.invalidateAndCancel() }
        let proxies = try await api.proxies()
        XCTAssertEqual(proxies.count, 3)
        XCTAssertEqual(proxies["Auto"]?.latestDelay, 88)
        XCTAssertEqual(proxies["GLOBAL"]?.now, "Auto")

        let snapshot = try await api.connectionsSnapshot()
        XCTAssertEqual(snapshot.downloadTotal, 1000)
        XCTAssertEqual(snapshot.uploadTotal, 200)
        XCTAssertEqual(snapshot.connections.count, 1)
        let connection = try XCTUnwrap(snapshot.connections.first)
        XCTAssertEqual(connection.metadata.displayHost, "example.com")
        XCTAssertEqual(connection.metadata.destinationPort, "443")
        XCTAssertEqual(connection.metadata.process, "Safari")
        XCTAssertEqual(connection.chains, ["Node A", "Auto"])
        XCTAssertNotNil(connection.startDate)

        let rules = try await api.rules()
        XCTAssertEqual(rules.first?.rulePayloadText, "example.com")
        let providers = try await api.proxyProviders()
        XCTAssertEqual(providers.first?.proxies?.count, 1)
    }

    func testStreamParsers() {
        XCTAssertEqual(MihomoStream.parseTraffic(#"{"up":10,"down":20}"#), TrafficSample(upload: 10, download: 20))
        XCTAssertEqual(MihomoStream.parseMemory(#"{"inuse":1024,"oslimit":0}"#), MemorySample(inUse: 1024, osLimit: 0))
        let log = MihomoStream.parseLog(#"{"type":"warning","payload":"hello"}"#)
        XCTAssertEqual(log?.level, "warning")
        XCTAssertEqual(log?.payload, "hello")
        let snapshot = MihomoStream.parseConnections(#"{"downloadTotal":1,"uploadTotal":2,"connections":[]}"#)
        XCTAssertEqual(snapshot?.downloadTotal, 1)
        XCTAssertNil(MihomoStream.parseTraffic("not json"))
    }
}

private extension RuleItem {
    var rulePayloadText: String { payload }
}

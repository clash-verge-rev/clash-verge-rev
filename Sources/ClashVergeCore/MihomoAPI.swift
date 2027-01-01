import Foundation

// MARK: - Wire models

public struct MihomoVersion: Decodable, Equatable, Sendable {
    public let version: String
    public let meta: Bool?

    public init(version: String, meta: Bool? = true) {
        self.version = version
        self.meta = meta
    }
}

public struct DelayHistory: Decodable, Equatable, Sendable {
    public let time: String?
    public let delay: Int
}

public struct ProxyNode: Decodable, Equatable, Sendable, Identifiable {
    public let name: String
    public let type: String
    public let now: String?
    public let all: [String]?
    public let history: [DelayHistory]?
    public let alive: Bool?
    public let hidden: Bool?
    public let icon: String?
    public let testUrl: String?
    public let udp: Bool?
    public let xudp: Bool?

    public var id: String { name }
    public var isGroup: Bool { all != nil }
    public var latestDelay: Int? {
        history?.last(where: { $0.delay > 0 })?.delay
    }

    public init(name: String, type: String, now: String? = nil, all: [String]? = nil, history: [DelayHistory]? = nil, alive: Bool? = nil, hidden: Bool? = nil, icon: String? = nil, testUrl: String? = nil, udp: Bool? = nil, xudp: Bool? = nil) {
        self.name = name
        self.type = type
        self.now = now
        self.all = all
        self.history = history
        self.alive = alive
        self.hidden = hidden
        self.icon = icon
        self.testUrl = testUrl
        self.udp = udp
        self.xudp = xudp
    }

    enum CodingKeys: String, CodingKey {
        case name, type, now, all, history, alive, hidden, icon, testUrl, udp, xudp
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        type = try container.decodeIfPresent(String.self, forKey: .type) ?? ""
        now = try container.decodeIfPresent(String.self, forKey: .now)
        all = try container.decodeIfPresent([String].self, forKey: .all)
        history = try container.decodeIfPresent([DelayHistory].self, forKey: .history)
        alive = try container.decodeIfPresent(Bool.self, forKey: .alive)
        hidden = try container.decodeIfPresent(Bool.self, forKey: .hidden)
        icon = try container.decodeIfPresent(String.self, forKey: .icon)
        testUrl = try container.decodeIfPresent(String.self, forKey: .testUrl)
        udp = try container.decodeIfPresent(Bool.self, forKey: .udp)
        xudp = try container.decodeIfPresent(Bool.self, forKey: .xudp)
    }
}

public struct ProxySubscriptionInfo: Decodable, Equatable, Sendable {
    public let upload: Int?
    public let download: Int?
    public let total: Int?
    public let expire: Int?
}

public struct ProxyProvider: Decodable, Equatable, Sendable, Identifiable {
    public let name: String
    public let vehicleType: String?
    public let testUrl: String?
    public let updatedAt: String?
    public let proxies: [ProxyNode]?
    public let subscriptionInfo: ProxySubscriptionInfo?

    public var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name, vehicleType, testUrl, updatedAt, proxies, subscriptionInfo
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        vehicleType = try container.decodeIfPresent(String.self, forKey: .vehicleType)
        testUrl = try container.decodeIfPresent(String.self, forKey: .testUrl)
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
        proxies = try? container.decodeIfPresent([ProxyNode].self, forKey: .proxies)
        subscriptionInfo = try? container.decodeIfPresent(ProxySubscriptionInfo.self, forKey: .subscriptionInfo)
    }
}

public struct RuleItem: Decodable, Equatable, Sendable, Identifiable {
    public let type: String
    public let payload: String
    public let proxy: String
    public let size: Int?
    public let index: Int?

    public var id: String { "\(index ?? 0)-\(type)-\(payload)-\(proxy)" }

    public init(type: String, payload: String, proxy: String, size: Int? = nil, index: Int? = nil) {
        self.type = type
        self.payload = payload
        self.proxy = proxy
        self.size = size
        self.index = index
    }
}

public struct RuleProvider: Decodable, Equatable, Sendable, Identifiable {
    public let name: String
    public let behavior: String?
    public let ruleCount: Int?
    public let updatedAt: String?
    public let vehicleType: String?
    public let format: String?

    public var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name, behavior, ruleCount, updatedAt, vehicleType, format
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        behavior = try container.decodeIfPresent(String.self, forKey: .behavior)
        ruleCount = try container.decodeIfPresent(Int.self, forKey: .ruleCount)
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
        vehicleType = try container.decodeIfPresent(String.self, forKey: .vehicleType)
        format = try container.decodeIfPresent(String.self, forKey: .format)
    }
}

public struct ConnectionMetadata: Decodable, Equatable, Sendable {
    public let network: String?
    public let type: String?
    public let sourceIP: String?
    public let destinationIP: String?
    public let sourcePort: String?
    public let destinationPort: String?
    public let host: String?
    public let dnsMode: String?
    public let processPath: String?
    public let specialProxy: String?
    public let inboundName: String?
    public let sniffHost: String?
    public let uid: Int?
    public let process: String?

    enum CodingKeys: String, CodingKey {
        case network, type, host, uid, process
        case sourceIP = "sourceIP"
        case destinationIP = "destinationIP"
        case sourcePort = "sourcePort"
        case destinationPort = "destinationPort"
        case dnsMode = "dnsMode"
        case processPath = "processPath"
        case specialProxy = "specialProxy"
        case inboundName = "inboundName"
        case sniffHost = "sniffHost"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        network = try c.decodeIfPresent(String.self, forKey: .network)
        type = try c.decodeIfPresent(String.self, forKey: .type)
        sourceIP = try c.decodeIfPresent(String.self, forKey: .sourceIP)
        destinationIP = try c.decodeIfPresent(String.self, forKey: .destinationIP)
        sourcePort = try c.decodeFlexibleString(forKey: .sourcePort)
        destinationPort = try c.decodeFlexibleString(forKey: .destinationPort)
        host = try c.decodeIfPresent(String.self, forKey: .host)
        dnsMode = try c.decodeIfPresent(String.self, forKey: .dnsMode)
        processPath = try c.decodeIfPresent(String.self, forKey: .processPath)
        specialProxy = try c.decodeIfPresent(String.self, forKey: .specialProxy)
        inboundName = try c.decodeIfPresent(String.self, forKey: .inboundName)
        sniffHost = try c.decodeIfPresent(String.self, forKey: .sniffHost)
        uid = try c.decodeIfPresent(Int.self, forKey: .uid)
        process = try c.decodeIfPresent(String.self, forKey: .process)
    }

    public var displayHost: String {
        if let host, !host.isEmpty { return host }
        if let destinationIP, !destinationIP.isEmpty { return destinationIP }
        return ""
    }
}

private extension KeyedDecodingContainer {
    func decodeFlexibleString(forKey key: Key) throws -> String? {
        if let value = try? decodeIfPresent(String.self, forKey: key) { return value }
        if let value = try? decodeIfPresent(Int.self, forKey: key) { return String(value) }
        return nil
    }
}

public struct ConnectionItem: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let metadata: ConnectionMetadata
    public let upload: Int
    public let download: Int
    public let start: String
    public let startDate: Date?
    public let chains: [String]
    public let rule: String
    public let rulePayload: String

    private static let fractionalDateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let standardDateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func parseStartDate(_ value: String) -> Date? {
        fractionalDateFormatter.date(from: value) ?? standardDateFormatter.date(from: value)
    }

    enum CodingKeys: String, CodingKey {
        case id, metadata, upload, download, start, chains, rule, rulePayload
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        metadata = try c.decodeIfPresent(ConnectionMetadata.self, forKey: .metadata) ?? ConnectionMetadata.empty
        upload = (try? c.decodeIfPresent(Int.self, forKey: .upload)) ?? 0
        download = (try? c.decodeIfPresent(Int.self, forKey: .download)) ?? 0
        let startValue = try c.decodeIfPresent(String.self, forKey: .start) ?? ""
        start = startValue
        startDate = Self.parseStartDate(startValue)
        chains = (try? c.decodeIfPresent([String].self, forKey: .chains)) ?? []
        rule = try c.decodeIfPresent(String.self, forKey: .rule) ?? ""
        rulePayload = try c.decodeIfPresent(String.self, forKey: .rulePayload) ?? ""
    }
}

public extension ConnectionMetadata {
    static let empty = ConnectionMetadata(raw: [:])

    init(raw: [String: String]) {
        self.network = raw["network"]
        self.type = raw["type"]
        self.sourceIP = raw["sourceIP"]
        self.destinationIP = raw["destinationIP"]
        self.sourcePort = raw["sourcePort"]
        self.destinationPort = raw["destinationPort"]
        self.host = raw["host"]
        self.dnsMode = raw["dnsMode"]
        self.processPath = raw["processPath"]
        self.specialProxy = raw["specialProxy"]
        self.inboundName = raw["inboundName"]
        self.sniffHost = raw["sniffHost"]
        self.uid = nil
        self.process = raw["process"]
    }
}

public struct ConnectionsSnapshot: Equatable, Sendable {
    public let downloadTotal: Int
    public let uploadTotal: Int
    public let connections: [ConnectionItem]

    public static let empty = ConnectionsSnapshot(downloadTotal: 0, uploadTotal: 0, connections: [])

    public init(downloadTotal: Int, uploadTotal: Int, connections: [ConnectionItem]) {
        self.downloadTotal = downloadTotal
        self.uploadTotal = uploadTotal
        self.connections = connections
    }
}

public struct RuntimeConfigSnapshot: Decodable, Equatable, Sendable {
    public let port: Int?
    public let socksPort: Int?
    public let mixedPort: Int?
    public let allowLan: Bool?
    public let mode: String?
    public let logLevel: String?
    public let ipv6: Bool?
    public let unifiedDelay: Bool?
    public let tun: Tun?

    public struct Tun: Decodable, Equatable, Sendable {
        public let enable: Bool?
        public let stack: String?
        public let autoRoute: Bool?
        public let strictRoute: Bool?
        public let autoDetectInterface: Bool?
        public let device: String?
        public let mtu: Int?
        public let dnsHijack: [String]?

        enum CodingKeys: String, CodingKey {
            case enable, stack, device, mtu
            case autoRoute = "auto-route"
            case strictRoute = "strict-route"
            case autoDetectInterface = "auto-detect-interface"
            case dnsHijack = "dns-hijack"
        }
    }

    enum CodingKeys: String, CodingKey {
        case port, mode, ipv6, tun
        case socksPort = "socks-port"
        case mixedPort = "mixed-port"
        case allowLan = "allow-lan"
        case logLevel = "log-level"
        case unifiedDelay = "unified-delay"
    }
}

public struct TrafficSample: Equatable, Sendable {
    public let upload: Int
    public let download: Int
    public init(upload: Int, download: Int) {
        self.upload = upload
        self.download = download
    }
    public static let zero = TrafficSample(upload: 0, download: 0)
}

public struct MemorySample: Equatable, Sendable {
    public let inUse: UInt64
    public let osLimit: UInt64
    public init(inUse: UInt64, osLimit: UInt64 = 0) {
        self.inUse = inUse
        self.osLimit = osLimit
    }
    public static let zero = MemorySample(inUse: 0, osLimit: 0)
}

public struct CoreLogMessage: Equatable, Sendable {
    public let level: String
    public let payload: String
    public init(level: String, payload: String) {
        self.level = level
        self.payload = payload
    }
}

// MARK: - API errors

public enum MihomoAPIError: Error, LocalizedError, Equatable, Sendable {
    case invalidURL
    case transport(String)
    case timeout
    case unauthorized
    case httpStatus(Int, String)
    case decoding(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid controller address"
        case .transport(let message): return "Core communication error: \(message)"
        case .timeout: return "Timeout"
        case .unauthorized: return "Core authorization failed. Check the controller secret."
        case .httpStatus(let code, let message): return message.isEmpty ? "Core returned HTTP \(code)" : message
        case .decoding(let message): return "Invalid core response: \(message)"
        }
    }

    public var isTimeout: Bool {
        if case .timeout = self { return true }
        if case .httpStatus = self { return false }
        return false
    }
}

// MARK: - REST client

public final class MihomoAPI: @unchecked Sendable {
    public let host: String
    public let port: Int
    public let secret: String
    private let session: URLSession

    public init(host: String = ClashDefaults.controllerHost, port: Int = ClashDefaults.controllerPort, secret: String = "", session: URLSession? = nil) {
        self.host = host
        self.port = port
        self.secret = secret
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 15
            config.timeoutIntervalForResource = 80
            config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            config.connectionProxyDictionary = [:]
            self.session = URLSession(configuration: config)
        }
    }

    public convenience init(clash: ClashConfig) {
        self.init(host: clash.controllerHost, port: clash.controllerPort, secret: clash.secret)
    }

    /// Cancels in-flight requests and releases the session's connections.
    public func invalidate() {
        session.invalidateAndCancel()
    }

    private func makeURL(path: String, query: [(String, String)] = []) throws -> URL {
        var components = URLComponents()
        components.scheme = "http"
        components.host = host
        components.port = port
        // Paths are assembled with `pathSegment` already percent-encoding dynamic
        // segments; assign the encoded path directly so `%` is not encoded again.
        components.percentEncodedPath = path.hasPrefix("/") ? path : "/" + path
        if !query.isEmpty {
            components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        }
        guard let url = components.url else { throw MihomoAPIError.invalidURL }
        return url
    }

    private static let segmentAllowed: CharacterSet = {
        var allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        allowed.insert(charactersIn: "-._~")
        return allowed
    }()

    public static func pathSegment(_ value: String) -> String {
        var encoded = value.addingPercentEncoding(withAllowedCharacters: segmentAllowed) ?? value
        // Keep dot segments from being normalised away by URL resolution.
        if encoded == "." || encoded == ".." {
            encoded = encoded.replacingOccurrences(of: ".", with: "%2E")
        }
        return encoded
    }

    private func request(_ method: String, _ path: String, query: [(String, String)] = [], body: Data? = nil, contentType: String? = "application/json", timeout: TimeInterval = 12) throws -> URLRequest {
        let url = try makeURL(path: path, query: query)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        if !secret.isEmpty {
            request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        }
        return request
    }

    private func send(_ request: URLRequest, allowEmpty: Bool = false) async throws -> Data {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw MihomoAPIError.transport("Missing HTTP response") }
            if http.statusCode == 401 || http.statusCode == 403 { throw MihomoAPIError.unauthorized }
            guard (200..<300).contains(http.statusCode) else {
                let message = Self.errorMessage(from: data) ?? String(data: data, encoding: .utf8) ?? ""
                if [408, 504].contains(http.statusCode) || message.lowercased().contains("timeout") {
                    throw MihomoAPIError.timeout
                }
                throw MihomoAPIError.httpStatus(http.statusCode, message)
            }
            if data.isEmpty && !allowEmpty { return Data() }
            return data
        } catch let error as MihomoAPIError {
            throw error
        } catch let error as URLError where error.code == .timedOut {
            throw MihomoAPIError.timeout
        } catch {
            throw MihomoAPIError.transport(error.localizedDescription)
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw MihomoAPIError.decoding(error.localizedDescription)
        }
    }

    static func errorMessage(from data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object["message"] as? String ?? object["error"] as? String
    }

    // MARK: Endpoints

    public func version() async throws -> MihomoVersion {
        let data = try await send(try request("GET", "/version"))
        return try decode(MihomoVersion.self, from: data)
    }

    public func configs() async throws -> RuntimeConfigSnapshot {
        let data = try await send(try request("GET", "/configs"))
        return try decode(RuntimeConfigSnapshot.self, from: data)
    }

    public func updateConfig(_ patch: [String: Any]) async throws {
        let body = try JSONSerialization.data(withJSONObject: patch)
        _ = try await send(try request("PATCH", "/configs", body: body), allowEmpty: true)
    }

    public func reloadConfig(path: String) async throws {
        struct ReloadRequest: Encodable { let path: String }
        let body = try JSONEncoder().encode(ReloadRequest(path: path))
        _ = try await send(try request("PUT", "/configs", query: [("force", "true")], body: body), allowEmpty: true)
    }

    public func updateGeo() async throws {
        _ = try await send(try request("POST", "/configs/geo", body: Data("{}".utf8)), allowEmpty: true)
    }

    public func proxies() async throws -> [String: ProxyNode] {
        struct Response: Decodable { let proxies: [String: ProxyNode] }
        let data = try await send(try request("GET", "/proxies"))
        return try decode(Response.self, from: data).proxies
    }

    public func selectProxy(group: String, name: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["name": name])
        _ = try await send(try request("PUT", "/proxies/\(Self.pathSegment(group))", body: body), allowEmpty: true)
    }

    public func delay(for name: String, url: String, timeout: Int) async throws -> Int {
        let data = try await send(try request("GET", "/proxies/\(Self.pathSegment(name))/delay", query: [
            ("timeout", String(timeout)),
            ("url", url),
        ], timeout: max(12, TimeInterval(timeout) / 1000 + 5)))
        struct Response: Decodable { let delay: Int }
        do {
            return try decode(Response.self, from: data).delay
        } catch {
            throw MihomoAPIError.decoding(error.localizedDescription)
        }
    }

    public func groupDelay(group: String, url: String, timeout: Int) async throws -> [String: Int] {
        let data = try await send(try request("GET", "/group/\(Self.pathSegment(group))/delay", query: [
            ("timeout", String(timeout)),
            ("url", url),
        ], timeout: max(12, TimeInterval(timeout) / 1000 + 5)))
        // Newer cores return { "delay": { name: ms } }, older ones return { name: ms } directly.
        if let wrapped = try? JSONDecoder().decode([String: [String: Int]].self, from: data), let values = wrapped["delay"] {
            return values
        }
        if let direct = try? JSONDecoder().decode([String: Int].self, from: data) {
            return direct
        }
        throw MihomoAPIError.decoding("Unexpected group delay response")
    }

    public func closeConnection(id: String) async throws {
        _ = try await send(try request("DELETE", "/connections/\(Self.pathSegment(id))"), allowEmpty: true)
    }

    public func closeAllConnections() async throws {
        _ = try await send(try request("DELETE", "/connections"), allowEmpty: true)
    }

    public func connectionsSnapshot() async throws -> ConnectionsSnapshot {
        struct Response: Decodable {
            let downloadTotal: Int?
            let uploadTotal: Int?
            let connections: [ConnectionItem]?
        }
        let data = try await send(try request("GET", "/connections"))
        let response = try decode(Response.self, from: data)
        return ConnectionsSnapshot(
            downloadTotal: response.downloadTotal ?? 0,
            uploadTotal: response.uploadTotal ?? 0,
            connections: response.connections ?? []
        )
    }

    public func rules() async throws -> [RuleItem] {
        struct Response: Decodable { let rules: [RuleItem] }
        let data = try await send(try request("GET", "/rules"))
        return try decode(Response.self, from: data).rules
    }

    public func proxyProviders() async throws -> [ProxyProvider] {
        struct Response: Decodable { let providers: [String: ProxyProvider] }
        let data = try await send(try request("GET", "/providers/proxies"))
        return try decode(Response.self, from: data).providers.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func updateProxyProvider(name: String) async throws {
        _ = try await send(try request("PUT", "/providers/proxies/\(Self.pathSegment(name))"), allowEmpty: true)
    }

    public func healthCheckProxyProvider(name: String, url: String? = nil, timeout: Int = 5000) async throws {
        var query: [(String, String)] = [("timeout", String(timeout))]
        if let url, !url.isEmpty { query.append(("url", url)) }
        _ = try await send(try request("GET", "/providers/proxies/\(Self.pathSegment(name))/healthcheck", query: query, timeout: max(12, TimeInterval(timeout) / 1000 + 5)), allowEmpty: true)
    }

    public func ruleProviders() async throws -> [RuleProvider] {
        struct Response: Decodable { let providers: [String: RuleProvider] }
        let data = try await send(try request("GET", "/providers/rules"))
        return try decode(Response.self, from: data).providers.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func updateRuleProvider(name: String) async throws {
        _ = try await send(try request("PUT", "/providers/rules/\(Self.pathSegment(name))"), allowEmpty: true)
    }

    public func groupInfo(name: String) async throws -> ProxyNode {
        let data = try await send(try request("GET", "/group/\(Self.pathSegment(name))"))
        return try decode(ProxyNode.self, from: data)
    }
}

// MARK: - WebSocket streams

public enum MihomoStreamChannel: Equatable, Sendable {
    case traffic
    case memory
    case logs(level: String)
    case connections

    var path: String {
        switch self {
        case .traffic: return "/traffic"
        case .memory: return "/memory"
        case .logs: return "/logs"
        case .connections: return "/connections"
        }
    }

    var query: [(String, String)] {
        switch self {
        case .logs(let level): return [("level", level)]
        default: return []
        }
    }
}

/// A self-reconnecting WebSocket stream against the mihomo controller.
///
/// Streams buffer a bounded number of newest frames, cancel their socket on task
/// cancellation, back off when reconnecting, and can be shut down deterministically
/// with `invalidate()`.
public final class MihomoStream: @unchecked Sendable {
    private struct Connection {
        let task: Task<Void, Never>
        let continuation: AsyncStream<String>.Continuation
    }

    private let host: String
    private let port: Int
    private let secret: String
    private let session: URLSession
    private let ownsSession: Bool
    private let lock = NSLock()
    private var connections: [UUID: Connection] = [:]
    private var invalidated = false

    public init(host: String = ClashDefaults.controllerHost, port: Int = ClashDefaults.controllerPort, secret: String = "", session: URLSession? = nil) {
        self.host = host
        self.port = port
        self.secret = secret
        if let session {
            self.session = session
            self.ownsSession = false
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 3_600
            configuration.connectionProxyDictionary = [:]
            self.session = URLSession(configuration: configuration)
            self.ownsSession = true
        }
    }

    public convenience init(clash: ClashConfig) {
        self.init(host: clash.controllerHost, port: clash.controllerPort, secret: clash.secret)
    }

    /// Cancels every producer/socket and finishes active streams so cancelled consumers wake up.
    public func invalidate() {
        lock.lock()
        invalidated = true
        let pending = Array(connections.values)
        connections.removeAll()
        lock.unlock()
        for connection in pending {
            connection.task.cancel()
            connection.continuation.finish()
        }
        if ownsSession { session.invalidateAndCancel() }
    }

    private func makeURL(channel: MihomoStreamChannel) -> URL? {
        var components = URLComponents()
        components.scheme = "ws"
        components.host = host
        components.port = port
        components.path = channel.path
        if !channel.query.isEmpty {
            components.queryItems = channel.query.map { URLQueryItem(name: $0.0, value: $0.1) }
        }
        return components.url
    }

    private func removeConnection(_ id: UUID) {
        lock.lock()
        connections.removeValue(forKey: id)
        lock.unlock()
    }

    /// Delivers raw text frames with bounded buffering. Reconnects with exponential backoff.
    public func messages(for channel: MihomoStreamChannel) -> AsyncStream<String> {
        let policy: AsyncStream<String>.Continuation.BufferingPolicy
        switch channel {
        case .logs: policy = .bufferingNewest(512)
        default: policy = .bufferingNewest(8)
        }
        let url = makeURL(channel: channel)
        let id = UUID()
        let secret = self.secret
        let session = self.session
        return AsyncStream(bufferingPolicy: policy) { [weak self] continuation in
            guard let self, let url else {
                continuation.finish()
                return
            }
            self.lock.lock()
            if self.invalidated {
                self.lock.unlock()
                continuation.finish()
                return
            }
            let task = Task {
                await Self.runProducer(url: url, secret: secret, session: session, continuation: continuation)
            }
            self.connections[id] = Connection(task: task, continuation: continuation)
            self.lock.unlock()
            continuation.onTermination = { [weak self] _ in
                task.cancel()
                self?.removeConnection(id)
            }
        }
    }

    private static func runProducer(url: URL, secret: String, session: URLSession, continuation: AsyncStream<String>.Continuation) async {
        var backoffNanoseconds: UInt64 = 2_000_000_000
        while !Task.isCancelled {
            var request = URLRequest(url: url)
            if !secret.isEmpty {
                request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
            }
            let socket = session.webSocketTask(with: request)
            socket.resume()
            do {
                while !Task.isCancelled {
                    let message = try await withTaskCancellationHandler {
                        try await socket.receive()
                    } onCancel: {
                        socket.cancel(with: .goingAway, reason: nil)
                    }
                    backoffNanoseconds = 2_000_000_000
                    switch message {
                    case .string(let text):
                        continuation.yield(text)
                    case .data(let data):
                        if let text = String(data: data, encoding: .utf8) { continuation.yield(text) }
                    @unknown default:
                        break
                    }
                }
            } catch {
                // Connection dropped or task cancelled; fall through to cleanup/reconnect.
            }
            socket.cancel(with: .goingAway, reason: nil)
            if Task.isCancelled { break }
            try? await Task.sleep(nanoseconds: backoffNanoseconds)
            backoffNanoseconds = min(backoffNanoseconds * 2, 30_000_000_000)
        }
        continuation.finish()
    }

    public static func parseTraffic(_ text: String) -> TrafficSample? {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let up = (object["up"] as? NSNumber)?.intValue ?? 0
        let down = (object["down"] as? NSNumber)?.intValue ?? 0
        return TrafficSample(upload: up, download: down)
    }

    public static func parseMemory(_ text: String) -> MemorySample? {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let inuse = (object["inuse"] as? NSNumber)?.uint64Value ?? 0
        let limit = (object["oslimit"] as? NSNumber)?.uint64Value ?? 0
        return MemorySample(inUse: inuse, osLimit: limit)
    }

    public static func parseLog(_ text: String) -> CoreLogMessage? {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let level = (object["type"] as? String) ?? "info"
        let payload = (object["payload"] as? String) ?? ""
        return CoreLogMessage(level: level, payload: payload)
    }

    public static func parseConnections(_ text: String) -> ConnectionsSnapshot? {
        guard let data = text.data(using: .utf8),
              let response = try? JSONDecoder().decode(ConnectionsSnapshotPayload.self, from: data) else { return nil }
        return ConnectionsSnapshot(
            downloadTotal: response.downloadTotal ?? 0,
            uploadTotal: response.uploadTotal ?? 0,
            connections: response.connections ?? []
        )
    }

    private struct ConnectionsSnapshotPayload: Decodable {
        let downloadTotal: Int?
        let uploadTotal: Int?
        let connections: [ConnectionItem]?
    }
}

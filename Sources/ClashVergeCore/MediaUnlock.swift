import Foundation

public enum UnlockStatus: String, Codable, Equatable, Sendable {
    case pending, yes, no, failed, risky, completed, disallowedIsp, originalsOnly, noDisney, unsupportedRegion, failedNetwork
}

public struct UnlockProvider: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let systemImage: String

    public init(id: String, name: String, systemImage: String) {
        self.id = id
        self.name = name
        self.systemImage = systemImage
    }
}

public struct UnlockResult: Equatable, Sendable {
    public let providerID: String
    public let status: UnlockStatus
    public let detail: String
    public let testedAt: Date

    public init(providerID: String, status: UnlockStatus, detail: String = "", testedAt: Date = Date()) {
        self.providerID = providerID
        self.status = status
        self.detail = detail
        self.testedAt = testedAt
    }
}

/// Checks whether popular services are reachable and unlocked through the current network path.
///
/// All checks are best-effort HTTP probes with short timeouts. They never throw; failures are
/// reported as `.failed`, `.failedNetwork`, or a more specific status.
public final class MediaUnlockService: @unchecked Sendable {
    public static let shared = MediaUnlockService()

    public static let browserUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleBrowser/1.0"

    public static let builtInProviders: [UnlockProvider] = [
        UnlockProvider(id: "netflix", name: "Netflix", systemImage: "play.rectangle.fill"),
        UnlockProvider(id: "youtube", name: "YouTube Premium", systemImage: "play.rectangle"),
        UnlockProvider(id: "disney_plus", name: "Disney+", systemImage: "sparkles"),
        UnlockProvider(id: "chatgpt", name: "ChatGPT", systemImage: "bubble.left.and.bubble.right.fill"),
        UnlockProvider(id: "claude", name: "Claude", systemImage: "text.bubble.fill"),
        UnlockProvider(id: "gemini", name: "Gemini", systemImage: "diamond.fill"),
        UnlockProvider(id: "spotify", name: "Spotify", systemImage: "music.note"),
        UnlockProvider(id: "tiktok", name: "TikTok", systemImage: "music.note.list"),
        UnlockProvider(id: "bilibili", name: "Bilibili", systemImage: "tv"),
        UnlockProvider(id: "bahamut", name: "Bahamut Anime", systemImage: "tv.fill"),
        UnlockProvider(id: "prime_video", name: "Prime Video", systemImage: "shippingbox.fill"),
        UnlockProvider(id: "muse", name: "Muse AI", systemImage: "wand.and.stars"),
    ]

    private static let requestTimeout: TimeInterval = 8
    private static let disneyAuthHeader = "Bearer ZGlzbmV5JmJyb3dzZXImMS4wLjA.Cu56AgSfBTDag5NiRA81oLHkDZfu5L3CKadnefEAY84"
    private static let claudeBlockedCodes: Set<String> = ["AF", "BY", "CN", "CU", "HK", "IR", "KP", "MO", "RU", "SY"]
    private static let geminiBlockedCodes: Set<String> = ["CHN", "RUS", "BLR", "CUB", "IRN", "PRK", "SYR"]
    private static let museAntiBotMarkers = ["Sorry, something went wrong", "static.facebook.com/images/logos"]

    private let session: URLSession

    public init(session: URLSession? = nil, localProxy: (host: String, port: Int)? = nil) {
        if let session {
            self.session = session
        } else {
            self.session = Self.makeSession(localProxy: localProxy)
        }
    }

    private static func makeSession(localProxy: (host: String, port: Int)?) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = 24
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        if let localProxy {
            let proxy: [AnyHashable: Any] = [
                "HTTPEnable": 1,
                "HTTPProxy": localProxy.host,
                "HTTPPort": localProxy.port,
                "HTTPSEnable": 1,
                "HTTPSProxy": localProxy.host,
                "HTTPSPort": localProxy.port,
            ]
            configuration.connectionProxyDictionary = proxy
        }
        return URLSession(configuration: configuration)
    }

    // MARK: Public API

    public func test(providerID: String, sessionOverride: URLSession? = nil) async -> UnlockResult {
        let activeSession = sessionOverride ?? session
        switch providerID {
        case "netflix":
            return await checkNetflix(session: activeSession)
        case "youtube":
            return await checkYouTube(session: activeSession)
        case "disney_plus":
            return await checkDisneyPlus(session: activeSession)
        case "chatgpt":
            return await checkChatGPT(session: activeSession)
        case "claude":
            return await checkClaude(session: activeSession)
        case "gemini":
            return await checkGemini(session: activeSession)
        case "spotify":
            return await checkSpotify(session: activeSession)
        case "tiktok":
            return await checkTikTok(session: activeSession)
        case "bilibili":
            return await checkBilibili(session: activeSession)
        case "bahamut":
            return await checkBahamut(session: activeSession)
        case "prime_video":
            return await checkPrimeVideo(session: activeSession)
        case "muse":
            return await checkMuse(session: activeSession)
        default:
            return UnlockResult(providerID: providerID, status: .failed, detail: "Unknown provider: \(providerID)")
        }
    }

    /// Runs every built-in check concurrently and returns results in `builtInProviders` order.
    public func testAll() async -> [UnlockResult] {
        let providers = Self.builtInProviders
        let byID = await withTaskGroup(of: UnlockResult.self, returning: [String: UnlockResult].self) { group in
            for provider in providers {
                group.addTask { await self.test(providerID: provider.id) }
            }
            var results: [String: UnlockResult] = [:]
            for await result in group {
                results[result.providerID] = result
            }
            return results
        }
        return providers.compactMap { byID[$0.id] }
    }

    public func testCustom(urlString: String) async -> UnlockResult {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty
        else {
            return UnlockResult(providerID: "custom", status: .failed, detail: "Invalid URL")
        }

        switch await send(trimmed, session: session) {
        case .failure(let message):
            return UnlockResult(providerID: "custom", status: .failedNetwork, detail: message)
        case .success(let reply):
            if (200..<400).contains(reply.status) {
                return UnlockResult(providerID: "custom", status: .yes, detail: "HTTP \(reply.status)")
            }
            return UnlockResult(providerID: "custom", status: .failed, detail: "HTTP \(reply.status)")
        }
    }

    // MARK: - Netflix

    private func checkNetflix(session: URLSession) async -> UnlockResult {
        let fastURL = "https://api.fast.com/netflix/speedtest/v2?https=true&token=YXNkZmFzZGxmbnNkYWZoYXNkZmhrYWxm&urlCount=5"
        if case .success(let reply) = await send(fastURL, headers: ["Accept": "application/json"], session: session) {
            if reply.status == 403 {
                return makeResult("netflix", .no, "IP banned by Netflix (Fast.com)")
            }
            if (200..<300).contains(reply.status),
               let country = Self.fastCountry(from: reply.data) {
                return makeResult("netflix", .yes, Self.detail("Available via Fast.com", region: country))
            }
        }

        async let firstTitle = send("https://www.netflix.com/title/81280792", session: session)
        async let secondTitle = send("https://www.netflix.com/title/70143836", session: session)
        let (first, second) = await (firstTitle, secondTitle)

        let firstStatus = Self.statusCode(from: first)
        let secondStatus = Self.statusCode(from: second)
        if firstStatus == nil, secondStatus == nil {
            return makeResult("netflix", .failedNetwork, "Unable to reach Netflix")
        }
        let status1 = firstStatus ?? 0
        let status2 = secondStatus ?? 0

        let verdict = Self.netflixTitleVerdict(status1: status1, status2: status2)
        switch verdict {
        case .originalsOnly:
            return makeResult("netflix", .originalsOnly, "Only Netflix originals are available")
        case .no:
            return makeResult("netflix", .no, "Netflix is not available in this region")
        case .yes:
            var region: String?
            if case .success(let reply) = await send("https://www.netflix.com/title/80018499", session: session) {
                region = Self.netflixRegion(from: reply.url)
            }
            if let region {
                return makeResult("netflix", .yes, Self.detail("Available", region: region))
            }
            return makeResult("netflix", .yes, "Available (region unknown)")
        default:
            return makeResult("netflix", .failed, "Unexpected Netflix response (HTTP \(status1)/\(status2))")
        }
    }

    public static func fastCountry(from data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let targets = object["targets"] as? [[String: Any]],
              let first = targets.first,
              let location = first["location"] as? [String: Any],
              let country = location["country"] as? String,
              !country.isEmpty
        else {
            return nil
        }
        return country.uppercased()
    }

    public static func netflixTitleVerdict(status1: Int, status2: Int) -> UnlockStatus {
        if status1 == 404 && status2 == 404 { return .originalsOnly }
        if status1 == 403 || status2 == 403 { return .no }
        let playable = [200, 301, 302, 303, 307, 308]
        if playable.contains(status1) || playable.contains(status2) { return .yes }
        return .failed
    }

    static func netflixRegion(from url: URL?) -> String? {
        guard let url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let segments = components.path.split(separator: "/").map(String.init)
        for segment in segments {
            let lower = segment.lowercased()
            if lower == "title" || lower == "watch" || lower == "browse" || lower == "latest" { continue }
            let code = lower.split(separator: "-").first.map(String.init) ?? lower
            if code.count == 2, code.allSatisfy({ $0.isASCII && $0.isLetter }) {
                return code.uppercased()
            }
            return nil
        }
        return nil
    }

    // MARK: - YouTube

    private func checkYouTube(session: URLSession) async -> UnlockResult {
        let outcome = await send(
            "https://www.youtube.com/premium?hl=en",
            headers: ["Accept-Language": "en-US,en;q=0.9"],
            session: session
        )
        switch outcome {
        case .failure(let message):
            return makeResult("youtube", .failedNetwork, message)
        case .success(let reply):
            let verdict = Self.youtubePremiumVerdict(status: reply.status, body: reply.body)
            return makeResult("youtube", verdict.status, verdict.detail)
        }
    }

    public static func youtubePremiumVerdict(status: Int, body: String) -> (status: UnlockStatus, detail: String) {
        let lower = body.lowercased()
        let region = extractYouTubeRegion(body)
        let unavailableMarkers = [
            "youtube premium is not available in your country",
            "premium is not available in your country",
            "premium is not available in your region",
        ]
        if unavailableMarkers.contains(where: { lower.contains($0) }) {
            return (.no, detail("Not available in your region", region: region))
        }
        if (200..<300).contains(status) {
            let markers = ["youtube premium", "ad-free", "\"browseid\":\"spunlimited\""]
            if markers.contains(where: { lower.contains($0) }) {
                return (.yes, detail("YouTube Premium available", region: region))
            }
        }
        return (.failed, detail("Inconclusive YouTube response", region: region))
    }

    static func extractYouTubeRegion(_ body: String) -> String? {
        for key in ["GL", "countryCode", "country_code"] {
            if let value = extractQuotedField(body, key: key), !value.isEmpty, value.count <= 5 {
                return value.uppercased()
            }
        }
        let markers = ["id=\"country-code\"", "id='country-code'"]
        for marker in markers {
            guard let range = body.range(of: marker) else { continue }
            let rest = body[range.upperBound...]
            guard let gt = rest.firstIndex(of: ">") else { continue }
            let after = rest[rest.index(after: gt)...]
            guard let lt = after.firstIndex(of: "<") else { continue }
            let value = after[..<lt].trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { return value.uppercased() }
        }
        return nil
    }

    // MARK: - Disney+

    private func checkDisneyPlus(session: URLSession) async -> UnlockResult {
        let auth = Self.disneyAuthHeader

        // 1. Device assertion
        let devicePayload: [String: Any] = [
            "deviceFamily": "browser",
            "applicationRuntime": "chrome",
            "deviceProfile": "windows",
            "attributes": [String: Any](),
        ]
        guard let deviceBody = try? JSONSerialization.data(withJSONObject: devicePayload) else {
            return makeResult("disney_plus", .failed, "Unable to build Disney+ request")
        }
        let deviceOutcome = await send(
            "https://disney.api.edge.bamgrid.com/devices",
            method: "POST",
            headers: ["Authorization": auth, "Content-Type": "application/json"],
            body: deviceBody,
            session: session
        )
        let assertion: String
        switch deviceOutcome {
        case .failure(let message):
            return makeResult("disney_plus", .failedNetwork, message)
        case .success(let reply):
            if reply.status == 403 {
                return makeResult("disney_plus", .noDisney, "IP banned by Disney+")
            }
            guard (200..<300).contains(reply.status),
                  let value = Self.extractQuotedField(reply.body, key: "assertion"),
                  !value.isEmpty
            else {
                return makeResult("disney_plus", .failed, "Unable to obtain Disney+ device assertion (HTTP \(reply.status))")
            }
            assertion = value
        }

        // 2. Token exchange
        let formPairs: [(String, String)] = [
            ("grant_type", "urn:ietf:params:oauth:grant-type:token-exchange"),
            ("latitude", "0"),
            ("longitude", "0"),
            ("platform", "browser"),
            ("subject_token", assertion),
            ("subject_token_type", "urn:bamtech:params:oauth:token-type:device"),
        ]
        let form = formPairs.map { "\($0.0)=\(Self.formEncode($0.1))" }.joined(separator: "&")
        let tokenOutcome = await send(
            "https://disney.api.edge.bamgrid.com/token",
            method: "POST",
            headers: ["Authorization": auth, "Content-Type": "application/x-www-form-urlencoded"],
            body: form.data(using: .utf8),
            session: session
        )
        let refreshToken: String
        switch tokenOutcome {
        case .failure(let message):
            return makeResult("disney_plus", .failedNetwork, message)
        case .success(let reply):
            if reply.status == 403 || reply.body.contains("forbidden-location") || reply.body.contains("403 ERROR") {
                return makeResult("disney_plus", .noDisney, "IP banned by Disney+")
            }
            guard let parsed = try? JSONSerialization.jsonObject(with: reply.data) as? [String: Any],
                  let token = parsed["refresh_token"] as? String,
                  !token.isEmpty
            else {
                return makeResult("disney_plus", .failed, "Unable to obtain Disney+ token (HTTP \(reply.status))")
            }
            refreshToken = token
        }

        // 3. GraphQL refresh token -> region / supported location
        let graphPayload: [String: Any] = [
            "query": "mutation refreshToken($input: RefreshTokenInput!) { refreshToken(refreshToken: $input) { activeSession { sessionId } } }",
            "variables": ["input": ["refreshToken": refreshToken]],
        ]
        guard let graphBody = try? JSONSerialization.data(withJSONObject: graphPayload) else {
            return makeResult("disney_plus", .failed, "Unable to build Disney+ GraphQL request")
        }
        let graphOutcome = await send(
            "https://disney.api.edge.bamgrid.com/graph/v1/device/graphql",
            method: "POST",
            headers: ["Authorization": auth, "Content-Type": "application/json"],
            body: graphBody,
            session: session
        )

        switch graphOutcome {
        case .failure(let message):
            return makeResult("disney_plus", .failedNetwork, message)
        case .success(let reply):
            guard (200..<300).contains(reply.status),
                  let json = try? JSONSerialization.jsonObject(with: reply.data)
            else {
                if let region = await disneyLandingRegion(session: session) {
                    return makeResult("disney_plus", .yes, Self.detail("Available (from main page)", region: region))
                }
                return makeResult("disney_plus", .failed, "Disney+ GraphQL failed (HTTP \(reply.status))")
            }

            guard let region = Self.findJSONString(json, key: "countryCode"), !region.isEmpty else {
                if let landingRegion = await disneyLandingRegion(session: session) {
                    return makeResult("disney_plus", .yes, Self.detail("Available (from main page)", region: landingRegion))
                }
                return makeResult("disney_plus", .no, "Disney+ is not available in this region")
            }

            let regionCode = region.uppercased()
            if regionCode == "JP" {
                return makeResult("disney_plus", .yes, Self.detail("Available", region: regionCode))
            }
            if await disneyLooksUnavailable(session: session) {
                return makeResult("disney_plus", .noDisney, Self.detail("Disney+ is unavailable here", region: regionCode))
            }
            switch Self.findJSONBool(json, key: "inSupportedLocation") {
            case .some(true):
                return makeResult("disney_plus", .yes, Self.detail("Available", region: regionCode))
            case .some(false):
                return makeResult("disney_plus", .unsupportedRegion, Self.detail("Not yet supported in this region", region: regionCode))
            case .none:
                return makeResult("disney_plus", .failed, "Unknown Disney+ region status for \(regionCode)")
            }
        }
    }

    private func disneyLooksUnavailable(session: URLSession) async -> Bool {
        guard case .success(let reply) = await send("https://disneyplus.com", session: session),
              let url = reply.url?.absoluteString.lowercased()
        else {
            return false
        }
        return url.contains("preview") || url.contains("unavailable")
    }

    private func disneyLandingRegion(session: URLSession) async -> String? {
        guard case .success(let reply) = await send("https://www.disneyplus.com/", session: session) else {
            return nil
        }
        return Self.extractQuotedField(reply.body, key: "region")
    }

    // MARK: - ChatGPT

    private func checkChatGPT(session: URLSession) async -> UnlockResult {
        var region: String?
        if case .success(let trace) = await send("https://chat.openai.com/cdn-cgi/trace", session: session) {
            region = Self.parseTraceLocation(trace.body)
        }

        switch await send("https://api.openai.com/compliance/cookie_requirements", session: session) {
        case .failure(let message):
            return makeResult("chatgpt", .failedNetwork, message)
        case .success(let reply):
            if reply.body.lowercased().contains("unsupported_country") {
                return makeResult("chatgpt", .no, Self.detail("Unsupported country/region", region: region))
            }
            if (200..<300).contains(reply.status) {
                return makeResult("chatgpt", .yes, Self.detail("Available", region: region))
            }
            if reply.status == 403 || reply.status == 451 {
                return makeResult("chatgpt", .no, Self.detail("Unsupported country/region", region: region))
            }
            return makeResult("chatgpt", .failed, Self.detail("HTTP \(reply.status)", region: region))
        }
    }

    // MARK: - Claude

    private func checkClaude(session: URLSession) async -> UnlockResult {
        switch await send("https://claude.ai/cdn-cgi/trace", session: session) {
        case .failure(let message):
            return makeResult("claude", .failedNetwork, message)
        case .success(let reply):
            guard let code = Self.parseTraceLocation(reply.body) else {
                return makeResult("claude", .failed, "Unable to determine region from trace")
            }
            let blocked = Self.claudeBlockedCodes.contains(code)
            return makeResult(
                "claude",
                blocked ? .no : .yes,
                Self.detail(blocked ? "Region blocked" : "Available", region: code)
            )
        }
    }

    // MARK: - Gemini

    private func checkGemini(session: URLSession) async -> UnlockResult {
        let outcome = await send("https://gemini.google.com", headers: ["Accept-Language": "en-US,en;q=0.9"], session: session)
        switch outcome {
        case .failure(let message):
            return makeResult("gemini", .failedNetwork, message)
        case .success(let reply):
            if let restricted = Self.classifyRestrictedStatus(reply.status), restricted != .failed {
                return makeResult("gemini", restricted, "Restricted (HTTP \(reply.status))")
            }
            guard let code = Self.geminiRegion(from: reply.body) else {
                return makeResult("gemini", .failed, "Unable to parse Gemini region (HTTP \(reply.status))")
            }
            let blocked = Self.geminiBlockedCodes.contains(code)
            return makeResult(
                "gemini",
                blocked ? .no : .yes,
                Self.detail(blocked ? "Region blocked" : "Available", region: code)
            )
        }
    }

    public static func geminiRegion(from body: String) -> String? {
        let marker = ",2,1,200,\""
        guard let range = body.range(of: marker) else { return nil }
        let rest = body[range.upperBound...]
        let candidate = String(rest.prefix(3))
        guard candidate.count == 3, candidate.allSatisfy({ $0.isASCII && $0.isUppercase && $0.isLetter }) else {
            return nil
        }
        return candidate
    }

    // MARK: - Spotify

    private func checkSpotify(session: URLSession) async -> UnlockResult {
        let outcome = await send(
            "https://www.spotify.com/api/content/v1/country-selector?platform=web&format=json",
            session: session
        )
        switch outcome {
        case .failure(let message):
            return makeResult("spotify", .failedNetwork, message)
        case .success(let reply):
            let region = Self.spotifyRegion(url: reply.url, body: reply.body)
            let status = Self.spotifyVerdict(status: reply.status, body: reply.body)
            let message: String
            switch status {
            case .yes: message = "Available"
            case .no: message = "Not available in your region"
            default: message = "Unexpected Spotify response (HTTP \(reply.status))"
            }
            return makeResult("spotify", status, Self.detail(message, region: region))
        }
    }

    public static func spotifyVerdict(status: Int, body: String) -> UnlockStatus {
        if let restricted = classifyRestrictedStatus(status) { return restricted }
        if body.lowercased().contains("not available in your country") { return .no }
        return .yes
    }

    static func spotifyRegion(url: URL?, body: String) -> String? {
        if let url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            let first = components.path.split(separator: "/").first.map(String.init) ?? ""
            if !first.isEmpty, first.lowercased() != "api" {
                let code = first.split(separator: "-").first.map(String.init) ?? first
                if code.count == 2, code.allSatisfy({ $0.isASCII && $0.isLetter }) {
                    return code.uppercased()
                }
            }
        }
        if let value = extractQuotedField(body, key: "countryCode"), !value.isEmpty, value.count <= 5 {
            return value.uppercased()
        }
        return nil
    }

    // MARK: - TikTok

    private func checkTikTok(session: URLSession) async -> UnlockResult {
        var (status, region, reachedNetwork) = await tiktokProbe("https://www.tiktok.com/cdn-cgi/trace", session: session)
        if !reachedNetwork {
            return makeResult("tiktok", .failedNetwork, "Unable to reach TikTok")
        }
        if region == nil || status == .failed {
            let fallback = await tiktokProbe("https://www.tiktok.com/", session: session)
            if status != .no { status = fallback.status }
            region = region ?? fallback.region
        }
        let message: String
        switch status {
        case .yes: message = "Available"
        case .no: message = "Not available in your region"
        case .failedNetwork: message = "Unable to reach TikTok"
        default: message = "Unexpected TikTok response"
        }
        return makeResult("tiktok", status, Self.detail(message, region: region))
    }

    private func tiktokProbe(_ urlString: String, session: URLSession) async -> (status: UnlockStatus, region: String?, reachedNetwork: Bool) {
        switch await send(urlString, session: session) {
        case .failure:
            return (.failedNetwork, nil, false)
        case .success(let reply):
            let verdict = Self.tiktokVerdict(status: reply.status, body: reply.body)
            return (verdict.status, verdict.region, true)
        }
    }

    public static func tiktokVerdict(status: Int, body: String) -> (status: UnlockStatus, region: String?) {
        let region = extractQuotedField(body, key: "region")?
            .split(separator: "-")
            .first
            .map { String($0).uppercased() }
        if let restricted = classifyRestrictedStatus(status) {
            return (restricted, region)
        }
        let lower = body.lowercased()
        let markers = ["access denied", "not available in your region", "tiktok is not available"]
        if markers.contains(where: { lower.contains($0) }) {
            return (.no, region)
        }
        return (.yes, region)
    }

    // MARK: - Bilibili

    private func checkBilibili(session: URLSession) async -> UnlockResult {
        let url = "https://api.bilibili.com/pgc/player/web/playurl?avid=82846771&qn=0&type=&otype=json&ep_id=307247&fourk=1&fnver=0&fnval=16&module=bangumi"
        switch await send(url, headers: ["Referer": "https://www.bilibili.com/"], session: session) {
        case .failure(let message):
            return makeResult("bilibili", .failedNetwork, message)
        case .success(let reply):
            guard let object = try? JSONSerialization.jsonObject(with: reply.data) as? [String: Any],
                  let code = (object["code"] as? NSNumber)?.intValue
            else {
                return makeResult("bilibili", .failed, "Invalid Bilibili response (HTTP \(reply.status))")
            }
            switch code {
            case 0:
                return makeResult("bilibili", .yes, "Available in mainland China")
            case -10403:
                return makeResult("bilibili", .no, "Region restricted (code -10403)")
            default:
                return makeResult("bilibili", .failed, "Bilibili API code \(code)")
            }
        }
    }

    // MARK: - Bahamut

    private func checkBahamut(session: URLSession) async -> UnlockResult {
        switch await send("https://ani.gamer.com.tw/ajax/getdeviceid.php", session: session) {
        case .failure(let message):
            return makeResult("bahamut", .failedNetwork, message)
        case .success(let reply):
            guard let deviceID = Self.extractQuotedField(reply.body, key: "deviceid"), !deviceID.isEmpty else {
                return makeResult("bahamut", .failed, "Unable to obtain Bahamut device id")
            }
            let encoded = Self.formEncode(deviceID)
            let tokenURL = "https://ani.gamer.com.tw/ajax/token.php?adID=89422&sn=37783&device=\(encoded)"
            switch await send(tokenURL, session: session) {
            case .failure(let message):
                return makeResult("bahamut", .failedNetwork, message)
            case .success(let tokenReply):
                guard tokenReply.body.contains("animeSn") else {
                    return makeResult("bahamut", .no, "Region restricted")
                }
                var region: String?
                if case .success(let page) = await send("https://ani.gamer.com.tw/", session: session),
                   let range = page.body.range(of: "data-geo=\"") {
                    let rest = page.body[range.upperBound...]
                    if let end = rest.firstIndex(of: "\"") {
                        let code = String(rest[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !code.isEmpty { region = code.uppercased() }
                    }
                }
                return makeResult("bahamut", .yes, Self.detail("Available", region: region))
            }
        }
    }

    // MARK: - Prime Video

    private func checkPrimeVideo(session: URLSession) async -> UnlockResult {
        let outcome = await send(
            "https://www.primevideo.com",
            headers: ["Accept-Language": "en-US,en;q=0.9"],
            session: session
        )
        switch outcome {
        case .failure(let message):
            return makeResult("prime_video", .failedNetwork, message)
        case .success(let reply):
            if reply.body.contains("isServiceRestricted") {
                return makeResult("prime_video", .no, "Service not available in your region")
            }
            if let region = Self.extractQuotedField(reply.body, key: "currentTerritory"), !region.isEmpty {
                return makeResult("prime_video", .yes, Self.detail("Available", region: region))
            }
            return makeResult("prime_video", .failed, "Unable to parse Prime Video page (HTTP \(reply.status))")
        }
    }

    // MARK: - Muse AI

    private func checkMuse(session: URLSession) async -> UnlockResult {
        switch await send("https://muse.ai", session: session) {
        case .failure(let message):
            return makeResult("muse", .failedNetwork, message)
        case .success(let reply):
            let landedHost = reply.url?.host?.lowercased()
            let antiBot = landedHost == "auth.muse.ai"
                || Self.museAntiBotMarkers.contains(where: { reply.body.contains($0) })
            if antiBot {
                return makeResult("muse", .risky, "Blocked by anti-bot verification")
            }
            if (200..<300).contains(reply.status) {
                return makeResult("muse", .yes, "Available")
            }
            if let restricted = Self.classifyRestrictedStatus(reply.status) {
                return makeResult("muse", restricted, "HTTP \(reply.status)")
            }
            return makeResult("muse", .failed, "Unexpected Muse AI response (HTTP \(reply.status))")
        }
    }

    // MARK: - Shared helpers

    private struct MediaHTTPReply {
        let status: Int
        let body: String
        let data: Data
        let url: URL?
    }

    private enum MediaHTTPOutcome {
        case success(MediaHTTPReply)
        case failure(String)
    }

    private func send(
        _ urlString: String,
        method: String = "GET",
        headers: [String: String] = [:],
        body: Data? = nil,
        session: URLSession
    ) async -> MediaHTTPOutcome {
        guard let url = URL(string: urlString) else {
            return .failure("Invalid URL")
        }
        var request = URLRequest(url: url, timeoutInterval: Self.requestTimeout)
        request.httpMethod = method
        request.httpBody = body
        request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .failure("Invalid server response")
            }
            let text = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1)
                ?? ""
            return .success(MediaHTTPReply(status: http.statusCode, body: text, data: data, url: http.url))
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    private func makeResult(_ providerID: String, _ status: UnlockStatus, _ detail: String) -> UnlockResult {
        UnlockResult(providerID: providerID, status: status, detail: detail, testedAt: Date())
    }

    private static func statusCode(from outcome: MediaHTTPOutcome) -> Int? {
        if case .success(let reply) = outcome { return reply.status }
        return nil
    }

    private static func formEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    // MARK: Pure classifiers

    public static func parseTraceLocation(_ body: String) -> String? {
        for rawLine in body.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("loc=") else { continue }
            let value = line.dropFirst(4).trimmingCharacters(in: .whitespaces).uppercased()
            return value.isEmpty ? nil : value
        }
        return nil
    }

    public static func extractQuotedField(_ body: String, key: String) -> String? {
        guard let keyRange = body.range(of: "\"\(key)\"") else { return nil }
        var rest = body[keyRange.upperBound...]
        guard let colon = rest.firstIndex(of: ":") else { return nil }
        rest = rest[rest.index(after: colon)...]
        rest = rest.drop(while: { $0.isWhitespace })
        guard rest.first == "\"" else { return nil }
        rest = rest.dropFirst()
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<end])
    }

    public static func classifyRestrictedStatus(_ status: Int) -> UnlockStatus? {
        if status == 403 || status == 451 { return .no }
        if !(200..<300).contains(status) { return .failed }
        return nil
    }

    public static func regionLabel(_ code: String) -> String {
        let upper = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !upper.isEmpty else { return "" }
        if upper.count == 2, upper.allSatisfy({ $0.isASCII && $0.isLetter }) {
            let base: UInt32 = 0x1F1E6
            var scalars: [UnicodeScalar] = []
            for scalar in upper.unicodeScalars {
                if let regional = UnicodeScalar(base + scalar.value - 65) {
                    scalars.append(regional)
                }
            }
            if scalars.count == 2 {
                return String(String.UnicodeScalarView(scalars)) + " " + upper
            }
        }
        return upper
    }

    public static func findJSONString(_ value: Any, key: String) -> String? {
        if let dictionary = value as? [String: Any] {
            if let direct = dictionary[key] as? String { return direct }
            for child in dictionary.values {
                if let found = findJSONString(child, key: key) { return found }
            }
        } else if let array = value as? [Any] {
            for child in array {
                if let found = findJSONString(child, key: key) { return found }
            }
        }
        return nil
    }

    public static func findJSONBool(_ value: Any, key: String) -> Bool? {
        if let dictionary = value as? [String: Any] {
            if let direct = dictionary[key] as? Bool { return direct }
            if let number = dictionary[key] as? NSNumber { return number.boolValue }
            for child in dictionary.values {
                if let found = findJSONBool(child, key: key) { return found }
            }
        } else if let array = value as? [Any] {
            for child in array {
                if let found = findJSONBool(child, key: key) { return found }
            }
        }
        return nil
    }

    private static func detail(_ text: String, region: String?) -> String {
        guard let region = region?.trimmingCharacters(in: .whitespacesAndNewlines), !region.isEmpty else {
            return text
        }
        let label = regionLabel(region)
        return label.isEmpty ? text : "\(text) · \(label)"
    }
}

import Darwin
import Foundation

public struct NetworkInterfaceInfo: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let addresses: [String]
    public let macAddress: String?

    public init(id: String, name: String, addresses: [String], macAddress: String? = nil) {
        self.id = id
        self.name = name
        self.addresses = addresses
        self.macAddress = macAddress
    }
}

public struct PublicIPInfo: Equatable, Sendable {
    public let ip: String
    public let city: String?
    public let region: String?
    public let country: String?
    public let org: String?
    public let timezone: String?

    public init(
        ip: String,
        city: String? = nil,
        region: String? = nil,
        country: String? = nil,
        org: String? = nil,
        timezone: String? = nil
    ) {
        self.ip = ip
        self.city = city
        self.region = region
        self.country = country
        self.org = org
        self.timezone = timezone
    }
}

public struct SystemInformation: Equatable, Sendable {
    public let osVersion: String
    public let hostname: String
    public let architecture: String
    public let appVersion: String

    public init(osVersion: String, hostname: String, architecture: String, appVersion: String) {
        self.osVersion = osVersion
        self.hostname = hostname
        self.architecture = architecture
        self.appVersion = appVersion
    }
}

public final class NetworkInfoService: @unchecked Sendable {
    public static let shared = NetworkInfoService()

    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 5
            configuration.timeoutIntervalForResource = 8
            configuration.waitsForConnectivity = false
            configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            self.session = URLSession(configuration: configuration)
        }
    }

    // MARK: Interfaces

    /// Enumerates non-loopback network interfaces with their addresses and MAC address.
    public static func interfaces() -> [NetworkInterfaceInfo] {
        var firstSeen: [String: Int] = [:]
        var order: [String] = []
        var addressesByName: [String: [String]] = [:]
        var macByName: [String: String] = [:]

        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let pointer = cursor {
            defer { cursor = pointer.pointee.ifa_next }
            guard let addr = pointer.pointee.ifa_addr else { continue }

            let name = String(cString: pointer.pointee.ifa_name)
            if name == "lo0" { continue }
            let flags = pointer.pointee.ifa_flags
            guard (flags & UInt32(IFF_UP)) != 0, (flags & UInt32(IFF_LOOPBACK)) == 0 else { continue }

            let family = addr.pointee.sa_family

            if family == UInt8(AF_LINK) {
                if macByName[name] == nil, let mac = macAddress(from: addr) {
                    macByName[name] = mac
                }
                continue
            }

            guard family == UInt8(AF_INET) || family == UInt8(AF_INET6) else { continue }
            let length = family == UInt8(AF_INET)
                ? socklen_t(MemoryLayout<sockaddr_in>.size)
                : socklen_t(MemoryLayout<sockaddr_in6>.size)

            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let address = String(cString: host)
            guard !address.isEmpty else { continue }
            if address == "127.0.0.1" || address == "::1" { continue }
            // Link-local IPv6 addresses are noisy and rarely useful in the UI.
            if family == UInt8(AF_INET6), address.lowercased().hasPrefix("fe80:") { continue }

            if firstSeen[name] == nil {
                firstSeen[name] = order.count
                order.append(name)
            }
            var list = addressesByName[name] ?? []
            if !list.contains(address) {
                list.append(address)
                addressesByName[name] = list
            }
        }

        let interfaces: [NetworkInterfaceInfo] = order.compactMap { name in
            guard let addresses = addressesByName[name], !addresses.isEmpty else { return nil }
            return NetworkInterfaceInfo(id: name, name: name, addresses: addresses, macAddress: macByName[name])
        }

        return interfaces.sorted { lhs, rhs in
            let l = sortKey(lhs.name)
            let r = sortKey(rhs.name)
            if l != r { return l < r }
            return lhs.name < rhs.name
        }
    }

    private static func sortKey(_ name: String) -> (Int, Int) {
        let lower = name.lowercased()
        if lower.hasPrefix("en") {
            let suffix = lower.dropFirst(2)
            return (0, Int(suffix) ?? 0)
        }
        if lower.hasPrefix("utun") || lower.hasPrefix("awdl") || lower.hasPrefix("llw") || lower.hasPrefix("bridge") {
            let digits = lower.drop { !$0.isNumber }
            return (2, Int(digits) ?? 0)
        }
        return (1, 0)
    }

    private static func macAddress(from address: UnsafeMutablePointer<sockaddr>) -> String? {
        let link = UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_dl.self)
        let nameLength = Int(link.pointee.sdl_nlen)
        let addressLength = Int(link.pointee.sdl_alen)
        guard addressLength == 6 else { return nil }

        let dataCapacity = MemoryLayout.size(ofValue: link.pointee.sdl_data)
        guard nameLength + addressLength <= dataCapacity else { return nil }

        let bytes: [UInt8] = withUnsafePointer(to: link.pointee.sdl_data) { pointer in
            pointer.withMemoryRebound(to: UInt8.self, capacity: dataCapacity) { raw in
                Array(UnsafeBufferPointer(start: raw + nameLength, count: addressLength))
            }
        }
        guard bytes.count == 6, bytes.contains(where: { $0 != 0 }) else { return nil }
        return bytes.map { String(format: "%02x", $0) }.joined(separator: ":")
    }

    // MARK: System information

    public static func systemInformation() -> SystemInformation {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let osVersion = "macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"

        var uts = utsname()
        uname(&uts)
        let architecture: String = withUnsafePointer(to: uts.machine) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: Int(_SYS_NAMELEN)) { String(cString: $0) }
        }

        return SystemInformation(
            osVersion: osVersion,
            hostname: ProcessInfo.processInfo.hostName,
            architecture: architecture,
            appVersion: ClashDefaults.appVersion
        )
    }

    // MARK: Public IP

    public func fetchPublicIP() async -> PublicIPInfo? {
        let endpoints = ["https://ipinfo.io/json", "https://api.ip.sb/geoip"]
        for endpoint in endpoints {
            guard let url = URL(string: endpoint) else { continue }
            var request = URLRequest(url: url, timeoutInterval: 5)
            request.httpMethod = "GET"
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("ClashVerge/\(ClashDefaults.appVersion)", forHTTPHeaderField: "User-Agent")
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { continue }
                if let info = Self.parsePublicIP(data) { return info }
            } catch {
                continue
            }
        }
        return nil
    }

    /// Parses either ipinfo.io or api.ip.sb JSON payloads.
    public static func parsePublicIP(_ data: Data) -> PublicIPInfo? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }

        func string(_ keys: String...) -> String? {
            for key in keys {
                if let value = object[key] as? String {
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { return trimmed }
                }
            }
            return nil
        }

        guard let ip = string("ip"), ip.contains(".") || ip.contains(":") else { return nil }
        return PublicIPInfo(
            ip: ip,
            city: string("city"),
            region: string("region", "region_name"),
            country: string("country", "country_code"),
            org: string("org", "organization"),
            timezone: string("timezone")
        )
    }
}

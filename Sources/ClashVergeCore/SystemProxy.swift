import Foundation

// MARK: - Process execution

public struct CommandResult: Equatable, Sendable {
    public let status: Int32
    public let stdout: String
    public let stderr: String

    public init(status: Int32, stdout: String = "", stderr: String = "") {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
    }
}

public protocol CommandRunning: Sendable {
    func run(executable: String, arguments: [String], administrator: Bool) async throws -> CommandResult
}

/// Shared, synchronous process launcher used by the command runner and other services.
enum ProcessExecution {
    private final class Buffer: @unchecked Sendable {
        var data = Data()
        let lock = NSLock()

        func set(_ value: Data) {
            lock.lock()
            data = value
            lock.unlock()
        }

        func get() -> Data {
            lock.lock()
            defer { lock.unlock() }
            return data
        }
    }

    static func run(
        executable: String,
        arguments: [String],
        currentDirectory: URL? = nil,
        environment: [String: String]? = nil
    ) throws -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let currentDirectory { process.currentDirectoryURL = currentDirectory }
        if let environment { process.environment = environment }

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            throw AppError("Failed to launch \(executable): \(error.localizedDescription)")
        }

        let outBuffer = Buffer()
        let errBuffer = Buffer()
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outBuffer.set(outPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errBuffer.set(errPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }

        process.waitUntilExit()
        group.wait()

        let stdout = String(data: outBuffer.get(), encoding: .utf8) ?? ""
        let stderr = String(data: errBuffer.get(), encoding: .utf8) ?? ""
        return CommandResult(status: process.terminationStatus, stdout: stdout, stderr: stderr)
    }
}

/// Runs commands directly, or through `osascript` with administrator privileges when requested.
public struct ProcessCommandRunner: CommandRunning {
    public init() {}

    public func run(executable: String, arguments: [String], administrator: Bool) async throws -> CommandResult {
        if administrator {
            let shell = Self.shellCommand(executable: executable, arguments: arguments)
            let script = "do shell script \(Self.appleScriptString(shell)) with administrator privileges"
            return try await Self.runAsync(executable: "/usr/bin/osascript", arguments: ["-e", script])
        }
        return try await Self.runAsync(executable: executable, arguments: arguments)
    }

    private static func runAsync(executable: String, arguments: [String]) async throws -> CommandResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result = try ProcessExecution.run(executable: executable, arguments: arguments)
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Wraps an argument in POSIX single quotes, escaping embedded single quotes.
    public static func shellQuote(_ argument: String) -> String {
        "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Builds a shell command line with every word safely quoted. Never use raw interpolation for commands.
    public static func shellCommand(executable: String, arguments: [String]) -> String {
        ([executable] + arguments).map(shellQuote).joined(separator: " ")
    }

    /// Encodes a value as an AppleScript string literal (including the surrounding quotes).
    public static func appleScriptString(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}

// MARK: - Status model

public struct SystemProxyStatus: Equatable, Sendable {
    public let enabled: Bool
    public let host: String
    public let port: Int
    public let bypass: [String]
    public let networkService: String?

    public init(enabled: Bool, host: String, port: Int, bypass: [String], networkService: String? = nil) {
        self.enabled = enabled
        self.host = host
        self.port = port
        self.bypass = bypass
        self.networkService = networkService
    }
}

struct ParsedProxyEndpoint: Equatable, Sendable {
    let enabled: Bool
    let host: String
    let port: Int
}

// MARK: - System proxy service

/// Controls the macOS system HTTP/HTTPS proxy and PAC settings via `networksetup`.
public final class SystemProxyService: @unchecked Sendable {
    public static let shared = SystemProxyService()

    public static let networksetupPath = "/usr/sbin/networksetup"
    static let routePath = "/sbin/route"

    private let runner: any CommandRunning

    public init(runner: any CommandRunning = ProcessCommandRunner()) {
        self.runner = runner
    }

    // MARK: Network service discovery

    /// Finds the active network service. The default route's interface wins (so Ethernet
    /// is selected when Wi-Fi is also enabled); otherwise Wi-Fi, then Ethernet, then the
    /// first enabled service is used.
    public func primaryNetworkService() async -> String? {
        var enabledServices: [String] = []
        let listResult = try? await runner.run(
            executable: Self.networksetupPath,
            arguments: ["-listallnetworkservices"],
            administrator: false
        )
        if let listResult, listResult.status == 0 {
            enabledServices = Self.parseNetworkServices(listResult.stdout)
        }

        // Prefer the interface that currently carries the default route.
        if let route = try? await runner.run(
            executable: Self.routePath,
            arguments: ["-n", "get", "default"],
            administrator: false
        ),
            route.status == 0,
            let device = Self.parseDefaultInterface(route.stdout),
            let order = try? await runner.run(
                executable: Self.networksetupPath,
                arguments: ["-listnetworkserviceorder"],
                administrator: false
            ),
            order.status == 0
        {
            let entries = Self.parseServiceOrder(order.stdout)
            if let mapped = Self.serviceName(forDevice: device, in: entries), !mapped.isEmpty {
                return mapped
            }
        }

        if let preferred = Self.preferredService(from: enabledServices) {
            return preferred
        }

        // Last resort: the first enabled service reported by networksetup.
        return enabledServices.first
    }

    static func parseNetworkServices(_ output: String) -> [String] {
        var services: [String] = []
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.lowercased().hasPrefix("an asterisk") { continue }
            if line.hasPrefix("*") { continue } // disabled service
            if line.lowercased().hasPrefix("** error") { continue }
            services.append(line)
        }
        return services
    }

    static func preferredService(from services: [String]) -> String? {
        guard !services.isEmpty else { return nil }

        func rank(_ service: String) -> Int? {
            let lower = service.lowercased()
            if lower == "wi-fi" || lower == "wifi" || lower == "airport" { return 0 }
            if lower.contains("wi-fi") || lower.contains("wifi") || lower.contains("airport") { return 1 }
            if lower == "ethernet" || lower.hasPrefix("ethernet") { return 2 }
            if lower.contains("ethernet") || lower.contains("lan") { return 3 }
            return nil
        }

        var bestService: String?
        var bestRank = Int.max
        for service in services {
            guard let value = rank(service), value < bestRank else { continue }
            bestRank = value
            bestService = service
        }
        return bestService
    }

    static func parseDefaultInterface(_ output: String) -> String? {
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.lowercased().hasPrefix("interface:") else { continue }
            let value = line.dropFirst("interface:".count).trimmingCharacters(in: .whitespaces)
            if !value.isEmpty { return value }
        }
        return nil
    }

    struct ServiceOrderEntry: Equatable, Sendable {
        let service: String
        let device: String
        let disabled: Bool
    }

    static func parseServiceOrder(_ output: String) -> [ServiceOrderEntry] {
        var entries: [ServiceOrderEntry] = []
        var pendingService: (name: String, disabled: Bool)?

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if line.lowercased().hasPrefix("an asterisk") { continue }

            // Detail line, e.g. "(Hardware Port: Wi-Fi, Device: en0)".
            if let service = pendingService, let range = line.range(of: "Device:") {
                let rest = line[range.upperBound...]
                let device = rest
                    .replacingOccurrences(of: ")", with: "")
                    .trimmingCharacters(in: .whitespaces)
                entries.append(ServiceOrderEntry(service: service.name, device: device, disabled: service.disabled))
                pendingService = nil
                continue
            }

            // Service line, e.g. "(1) Wi-Fi" or "(*) Wi-Fi" for a disabled service.
            if line.hasPrefix("("), let close = line.firstIndex(of: ")") {
                let marker = line[line.index(after: line.startIndex)..<close].trimmingCharacters(in: .whitespaces)
                guard marker == "*" || !marker.isEmpty && marker.allSatisfy(\.isNumber) else { continue }
                var name = line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
                var disabled = marker == "*"
                if name.hasPrefix("*") {
                    disabled = true
                    name = String(name.dropFirst()).trimmingCharacters(in: .whitespaces)
                }
                pendingService = name.isEmpty ? nil : (name, disabled)
            }
        }
        return entries
    }

    static func serviceName(forDevice device: String, in entries: [ServiceOrderEntry]) -> String? {
        let target = device.lowercased()
        let matches = entries.filter { $0.device.lowercased() == target && !$0.device.isEmpty }
        if let enabled = matches.first(where: { !$0.disabled }) { return enabled.service }
        return matches.first?.service
    }

    // MARK: Status

    public func status() async -> SystemProxyStatus {
        guard let service = await primaryNetworkService() else {
            return SystemProxyStatus(enabled: false, host: "", port: 0, bypass: [], networkService: nil)
        }
        return await status(for: service)
    }

    func status(for service: String) async -> SystemProxyStatus {
        let web = await fetchEndpoint(flag: "-getwebproxy", service: service)
        let secure = await fetchEndpoint(flag: "-getsecurewebproxy", service: service)
        let bypassOutput = await readNetworksetup(["-getproxybypassdomains", service])
        let bypass = Self.parseBypass(bypassOutput ?? "")

        let enabled = web.enabled || secure.enabled
        let chosen: ParsedProxyEndpoint
        if web.enabled {
            chosen = web
        } else if secure.enabled {
            chosen = secure
        } else if !web.host.isEmpty || web.port != 0 {
            chosen = web
        } else {
            chosen = secure
        }

        return SystemProxyStatus(
            enabled: enabled,
            host: chosen.host,
            port: chosen.port,
            bypass: bypass,
            networkService: service
        )
    }

    private func fetchEndpoint(flag: String, service: String) async -> ParsedProxyEndpoint {
        guard let output = await readNetworksetup([flag, service]) else {
            return ParsedProxyEndpoint(enabled: false, host: "", port: 0)
        }
        return Self.parseProxyOutput(output)
    }

    private func readNetworksetup(_ arguments: [String]) async -> String? {
        guard let result = try? await runner.run(
            executable: Self.networksetupPath,
            arguments: arguments,
            administrator: false
        ), result.status == 0 else {
            return nil
        }
        return result.stdout
    }

    static func parseProxyOutput(_ output: String) -> ParsedProxyEndpoint {
        var enabled = false
        var host = ""
        var port = 0

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)

            switch key {
            case "enabled":
                enabled = value.lowercased() == "yes" || value == "1" || value.lowercased() == "true"
            case "server":
                host = value
            case "port":
                port = Int(value) ?? 0
            default:
                break
            }
        }
        return ParsedProxyEndpoint(enabled: enabled, host: host, port: port)
    }

    static func parseBypass(_ output: String) -> [String] {
        var domains: [String] = []
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let lower = line.lowercased()
            if lower.contains("there aren't any bypass domains") || lower.contains("no bypass domains") { continue }
            if lower.hasPrefix("** error") { continue }
            domains.append(line)
        }
        return domains
    }

    // MARK: Applying settings

    public func enable(host: String, port: Int, bypass: [String]) async throws {
        guard let service = await primaryNetworkService() else {
            throw AppError("Unable to determine the primary network service.")
        }
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanHost.isEmpty else { throw AppError("Proxy host must not be empty.") }
        guard (1...65535).contains(port) else { throw AppError("Proxy port \(port) is out of range.") }

        let cleanBypass = bypass
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        try await runSetter(["-setwebproxy", service, cleanHost, String(port)])
        try await runSetter(["-setsecurewebproxy", service, cleanHost, String(port)])
        try await runSetter(["-setwebproxystate", service, "on"])
        try await runSetter(["-setsecurewebproxystate", service, "on"])
        try await runSetter(["-setsocksfirewallproxystate", service, "off"])
        try await runSetter(["-setautoproxystate", service, "off"])
        let domains = cleanBypass.isEmpty ? ["Empty"] : cleanBypass
        try await runSetter(["-setproxybypassdomains", service] + domains)
    }

    public func disable() async throws {
        guard let service = await primaryNetworkService() else { return }
        try await runSetter(["-setwebproxystate", service, "off"])
        try await runSetter(["-setsecurewebproxystate", service, "off"])
        try await runSetter(["-setsocksfirewallproxystate", service, "off"])
        try await runSetter(["-setautoproxystate", service, "off"])
        try await runSetter(["-setproxybypassdomains", service, "Empty"])
    }

    public func setEnabled(_ enabled: Bool, host: String, port: Int, bypass: [String]) async throws {
        if enabled {
            try await enable(host: host, port: port, bypass: bypass)
        } else {
            try await disable()
        }
    }

    // MARK: PAC (Auto Proxy)

    /// Enables PAC mode using `url`, disabling the manual web/secure/socks proxies.
    public func enablePAC(url: String) async throws {
        guard let service = await primaryNetworkService() else {
            throw AppError("Unable to determine the primary network service.")
        }
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AppError("PAC URL must not be empty.") }

        try await runSetter(["-setautoproxyurl", service, trimmed])
        try await runSetter(["-setautoproxystate", service, "on"])
        try await runSetter(["-setwebproxystate", service, "off"])
        try await runSetter(["-setsecurewebproxystate", service, "off"])
        try await runSetter(["-setsocksfirewallproxystate", service, "off"])
    }

    /// Disables PAC (auto proxy) mode.
    public func disablePAC() async throws {
        guard let service = await primaryNetworkService() else { return }
        try await runSetter(["-setautoproxystate", service, "off"])
    }

    /// Reads the PAC (auto proxy) URL and enabled state for the primary service.
    public func pacStatus() async -> (enabled: Bool, url: String)? {
        guard let service = await primaryNetworkService(),
              let output = await readNetworksetup(["-getautoproxyurl", service]) else {
            return nil
        }
        var enabled = false
        var url = ""
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "enabled": enabled = value.lowercased() == "yes"
            case "url": url = value
            default: break
            }
        }
        return (enabled, url)
    }

    // MARK: Command execution

    /// Runs a mutating `networksetup` command, retrying through osascript when elevation is required.
    private func runSetter(_ arguments: [String]) async throws {
        let direct = try await runner.run(executable: Self.networksetupPath, arguments: arguments, administrator: false)
        if direct.status == 0 { return }

        guard Self.requiresAdministrator(direct) else {
            throw AppError(Self.errorMessage(arguments: arguments, result: direct))
        }

        let elevated = try await runner.run(executable: Self.networksetupPath, arguments: arguments, administrator: true)
        if elevated.status == 0 { return }
        throw AppError(Self.errorMessage(arguments: arguments, result: elevated))
    }

    static func requiresAdministrator(_ result: CommandResult) -> Bool {
        guard result.status != 0 else { return false }
        let message = (result.stderr + "\n" + result.stdout).lowercased()
        let markers = [
            "admin", "privilege", "permission", "not authorized", "authorization",
            "must be root", "must be run as", "as root", "operation not permitted",
            "sudo", "access denied",
        ]
        return markers.contains { message.contains($0) }
    }

    static func errorMessage(arguments: [String], result: CommandResult) -> String {
        let detail = [result.stderr, result.stdout]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        let command = arguments.first ?? "networksetup"
        if let detail {
            return "networksetup \(command) failed (exit \(result.status)): \(detail)"
        }
        return "networksetup \(command) failed with exit status \(result.status)."
    }

    // MARK: Bypass formatting

    public static func bypassList(useDefault: Bool, custom: String) -> [String] {
        var result: [String] = []
        var seen = Set<String>()

        func append(_ value: String) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if seen.insert(trimmed.lowercased()).inserted {
                result.append(trimmed)
            }
        }

        let customItems = custom.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "\n" || $0 == "\r" })
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        // Match the legacy behaviour: an empty custom list always falls back to the defaults.
        if customItems.isEmpty {
            for item in ClashDefaults.defaultBypass.split(separator: ",") {
                append(String(item))
            }
            return result
        }

        if useDefault {
            for item in ClashDefaults.defaultBypass.split(separator: ",") {
                append(String(item))
            }
        }
        for item in customItems {
            append(item)
        }
        return result
    }

    public static func bypassString(useDefault: Bool, custom: String) -> String {
        bypassList(useDefault: useDefault, custom: custom).joined(separator: ",")
    }
}

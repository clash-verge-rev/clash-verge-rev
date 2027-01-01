import Foundation
import JavaScriptCore
import Darwin

public struct SequenceOverride: Equatable, Sendable {
    public var prepend: [YAMLValue]
    public var append: [YAMLValue]
    public var delete: [String]

    public init(prepend: [YAMLValue] = [], append: [YAMLValue] = [], delete: [String] = []) {
        self.prepend = prepend
        self.append = append
        self.delete = delete
    }
}

public struct RuntimeRenderInput: Sendable {
    public var profileConfig: YAMLValue
    public var profileName: String
    public var globalMerge: YAMLValue?
    public var globalScript: String?
    public var profileMerge: YAMLValue?
    public var profileScript: String?
    public var rulesOverride: YAMLValue?
    public var proxiesOverride: YAMLValue?
    public var groupsOverride: YAMLValue?
    public var clashConfig: ClashConfig
    public var verge: VergeConfig
    public var profileUID: String?
    public var dnsConfig: YAMLValue?
    public var dnsOverrideEnabled: Bool

    public init(
        profileConfig: YAMLValue,
        profileName: String,
        globalMerge: YAMLValue? = nil,
        globalScript: String? = nil,
        profileMerge: YAMLValue? = nil,
        profileScript: String? = nil,
        rulesOverride: YAMLValue? = nil,
        proxiesOverride: YAMLValue? = nil,
        groupsOverride: YAMLValue? = nil,
        clashConfig: ClashConfig,
        verge: VergeConfig,
        profileUID: String? = nil,
        dnsConfig: YAMLValue? = nil,
        dnsOverrideEnabled: Bool = false
    ) {
        self.profileConfig = profileConfig
        self.profileName = profileName
        self.globalMerge = globalMerge
        self.globalScript = globalScript
        self.profileMerge = profileMerge
        self.profileScript = profileScript
        self.rulesOverride = rulesOverride
        self.proxiesOverride = proxiesOverride
        self.groupsOverride = groupsOverride
        self.clashConfig = clashConfig
        self.verge = verge
        self.profileUID = profileUID
        self.dnsConfig = dnsConfig
        self.dnsOverrideEnabled = dnsOverrideEnabled
    }
}

private let cvControlPlaneKeys: [String] = [
    "external-controller",
    "external-controller-unix",
    "external-controller-pipe",
    "external-controller-cors",
    "secret",
    "mixed-port",
    "socks-port",
    "port",
    "redir-port",
    "mode",
    "allow-lan",
    "log-level",
    "ipv6",
    "unified-delay",
]

private let cvTunGuiKeys: [String] = [
    "stack",
    "device",
    "auto-route",
    "route-exclude-address",
    "auto-detect-interface",
    "dns-hijack",
    "dns-mode",
    "strict-route",
    "mtu",
]

private let cvBuiltinPolicies: Set<String> = ["DIRECT", "REJECT", "REJECT-DROP", "PASS", "PASS-RULE"]

private struct CVAuthoritativeFields {
    var controlPlane: [String: YAMLValue]
    var tunKeys: [String]
    var tunValues: [String: YAMLValue]
    var dns: [String: YAMLValue]
    var hosts: YAMLValue?
}

private final class CVScriptLogBox {
    var entries: [ScriptLogEntry] = []
    var totalBytes = 0

    func append(level: String, message: String) {
        guard entries.count < 1000 else { return }
        let bytes = level.utf8.count + message.utf8.count
        guard totalBytes + bytes <= 1_048_576 else { return }
        totalBytes += bytes
        entries.append(ScriptLogEntry(level: level, message: message))
    }
}

private final class ScriptRunnerDataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.lock(); data.append(chunk); lock.unlock()
    }
    func get() -> Data {
        lock.lock(); defer { lock.unlock() }
        return data
    }
}

public enum ConfigRenderer {
    private struct ScriptRunnerOutcome {
        let response: [String: Any]?
        let timedOut: Bool
        let launchError: String?
    }

    private static func scriptRunnerURL() -> URL? {
        let fm = FileManager.default
        if let explicit = ProcessInfo.processInfo.environment["CLASH_VERGE_SCRIPT_RUNNER"], !explicit.isEmpty {
            let url = URL(fileURLWithPath: explicit)
            if fm.isExecutableFile(atPath: url.path) { return url }
        }
        var candidates: [URL] = []
        if let executable = Bundle.main.executableURL {
            candidates.append(executable.deletingLastPathComponent().appendingPathComponent("ClashVergeScriptRunner"))
        }
        if let resource = Bundle.main.resourceURL {
            candidates.append(resource.appendingPathComponent("ClashVergeScriptRunner"))
        }
        return candidates.first { fm.isExecutableFile(atPath: $0.path) }
    }

    private static func runScriptRunner(_ request: [String: Any], timeout: TimeInterval = 5) -> ScriptRunnerOutcome {
        guard let helper = scriptRunnerURL() else {
            return ScriptRunnerOutcome(response: nil, timedOut: false, launchError: "runner unavailable")
        }
        guard let input = try? JSONSerialization.data(withJSONObject: request) else {
            return ScriptRunnerOutcome(response: nil, timedOut: false, launchError: "invalid request")
        }
        let process = Process()
        process.executableURL = helper
        process.arguments = []
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        process.standardInput = inPipe
        process.standardOutput = outPipe
        process.standardError = errPipe
        do {
            try process.run()
        } catch {
            return ScriptRunnerOutcome(response: nil, timedOut: false, launchError: error.localizedDescription)
        }
        // Feed stdin, then drain stdout/stderr concurrently so large results never deadlock a pipe.
        inPipe.fileHandleForWriting.write(input)
        try? inPipe.fileHandleForWriting.close()
        let outBox = ScriptRunnerDataBox()
        let errBox = ScriptRunnerDataBox()
        let group = DispatchGroup()
        DispatchQueue.global(qos: .utility).async(group: group) {
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            outBox.append(data)
        }
        DispatchQueue.global(qos: .utility).async(group: group) {
            let data = errPipe.fileHandleForReading.readDataToEndOfFile()
            errBox.append(data)
        }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            usleep(10_000)
        }
        var timedOut = false
        if process.isRunning {
            timedOut = true
            process.terminate()
            let killDeadline = Date().addingTimeInterval(0.25)
            while process.isRunning && Date() < killDeadline { usleep(10_000) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        process.waitUntilExit()
        group.wait()
        if timedOut {
            return ScriptRunnerOutcome(response: nil, timedOut: true, launchError: nil)
        }
        let output = outBox.get()
        guard let object = try? JSONSerialization.jsonObject(with: output) as? [String: Any] else {
            return ScriptRunnerOutcome(response: nil, timedOut: false, launchError: "invalid runner response")
        }
        return ScriptRunnerOutcome(response: object, timedOut: false, launchError: nil)
    }

    private static func scriptLogs(from response: [String: Any]?) -> [ScriptLogEntry] {
        guard let raw = response?["logs"] as? [[String: Any]] else { return [] }
        return raw.compactMap { entry in
            guard let level = entry["level"] as? String, let message = entry["message"] as? String else { return nil }
            return ScriptLogEntry(level: level, message: message)
        }
    }

    // MARK: Public API

    public static func validateScript(_ source: String) throws -> Bool {
        if scriptRunnerURL() != nil {
            let outcome = runScriptRunner(["action": "validate", "script": source])
            if outcome.timedOut {
                throw ScriptError("Script execution timed out after 5 seconds")
            }
            guard outcome.launchError == nil, let response = outcome.response else {
                throw ScriptError("Script runner failed: \(outcome.launchError ?? "no response")")
            }
            if response["ok"] as? Bool == true {
                return response["hasMain"] as? Bool ?? false
            }
            throw ScriptError(response["error"] as? String ?? "Script evaluation failed")
        }
        guard let context = JSContext() else {
            throw ScriptError("Unable to create JavaScript context")
        }
        _ = context.evaluateScript(
            "var console = Object.freeze({log:function(){},info:function(){},warn:function(){},error:function(){},debug:function(){},table:function(){}});"
        )
        _ = context.evaluateScript(source)
        if let exception = context.exception {
            context.exception = nil
            throw ScriptError(exception.toString() ?? "Script evaluation failed")
        }
        let result = context.evaluateScript("typeof main === 'function'")
        if let exception = context.exception {
            context.exception = nil
            throw ScriptError(exception.toString() ?? "Script evaluation failed")
        }
        return result?.toBool() ?? false
    }

    public static func parseSequenceOverride(_ value: YAMLValue?) -> SequenceOverride? {
        guard let value, let map = value.objectValue else { return nil }
        let prepend = map["prepend"]?.arrayValue ?? []
        let append = map["append"]?.arrayValue ?? []
        let delete = (map["delete"]?.arrayValue ?? []).compactMap { $0.stringValue ?? $0.scalarString }
        return SequenceOverride(prepend: prepend, append: append, delete: delete)
    }

    public static func render(_ input: RuntimeRenderInput) throws -> RenderedRuntimeConfig {
        var config = input.profileConfig
        if config.isNull {
            config = .object([:])
        }
        guard case .object = config else {
            throw AppError("Profile configuration must be a YAML mapping")
        }
        config = lowercaseTopLevelKeys(config)

        applySequenceOverrides(&config, input: input)
        mergeClashConfig(&config, clashConfig: input.clashConfig, verge: input.verge)
        config = lowercaseTopLevelKeys(config)

        if input.verge.enableBuiltinEnhanced {
            applyBuiltinEnhanced(&config)
        }

        applyTunMode(&config, enable: input.verge.enableTunMode)

        var appliedDNS: [String: YAMLValue] = [:]
        if input.dnsOverrideEnabled, let dnsConfig = input.dnsConfig, dnsConfig.objectValue != nil {
            appliedDNS = mergeDNSConfig(&config, dnsConfig: dnsConfig)
        }

        config = lowercaseTopLevelKeys(config)
        let authoritative = captureAuthoritative(
            config: config,
            appliedDNS: appliedDNS
        )

        var scriptLogs: [String: [ScriptLogEntry]] = [:]
        var discardedKeys: [String] = []
        var discardedSeen = Set<String>()

        var globalLogs: [ScriptLogEntry] = []
        if let globalMerge = input.globalMerge {
            applyMerge(&config, merge: globalMerge)
            let discarded = enforceAuthoritative(&config, auth: authoritative)
            globalLogs.append(contentsOf: recordDiscarded(discarded, into: &discardedKeys, seen: &discardedSeen))
        }
        if let globalScript = input.globalScript {
            applyScript(&config, script: globalScript, profileName: input.profileName, logs: &globalLogs)
            let discarded = enforceAuthoritative(&config, auth: authoritative)
            globalLogs.append(contentsOf: recordDiscarded(discarded, into: &discardedKeys, seen: &discardedSeen))
        }
        if !globalLogs.isEmpty { scriptLogs["global"] = globalLogs }

        var profileLogs: [ScriptLogEntry] = []
        if let profileMerge = input.profileMerge {
            applyMerge(&config, merge: profileMerge)
            let discarded = enforceAuthoritative(&config, auth: authoritative)
            profileLogs.append(contentsOf: recordDiscarded(discarded, into: &discardedKeys, seen: &discardedSeen))
        }
        if let profileScript = input.profileScript {
            applyScript(&config, script: profileScript, profileName: input.profileName, logs: &profileLogs)
            let discarded = enforceAuthoritative(&config, auth: authoritative)
            profileLogs.append(contentsOf: recordDiscarded(discarded, into: &discardedKeys, seen: &discardedSeen))
        }
        if !profileLogs.isEmpty { scriptLogs["profile"] = profileLogs }

        let finalDiscarded = enforceAuthoritative(&config, auth: authoritative)
        _ = recordDiscarded(finalDiscarded, into: &discardedKeys, seen: &discardedSeen)

        applyNativeDNSDefault(&config)
        ensureTunDefaultMtu(&config)
        cleanupProxyGroups(&config)
        sanitizeTunnelsProxy(&config)
        config = lowercaseTopLevelKeys(config)

        let yaml = config.serialize()
        return RenderedRuntimeConfig(
            config: config,
            yaml: yaml,
            scriptLogs: scriptLogs,
            discardedKeys: discardedKeys
        )
    }
}

// MARK: - Sequence overrides

private extension ConfigRenderer {
    static func itemName(_ item: YAMLValue) -> String? {
        if let string = item.stringValue { return string }
        if let map = item.objectValue {
            return map["name"]?.stringValue ?? map["name"]?.scalarString
        }
        return nil
    }

    static func isSelectorGroup(_ group: [String: YAMLValue]) -> Bool {
        let type = group["type"]?.stringValue?.lowercased() ?? ""
        return type == "select" || type == "selector"
    }

    static func applySequenceOverrides(_ config: inout YAMLValue, input: RuntimeRenderInput) {
        if let rules = parseSequenceOverride(input.rulesOverride) {
            applySequence(rules, to: &config, field: "rules")
        }
        if let proxies = parseSequenceOverride(input.proxiesOverride) {
            applySequence(proxies, to: &config, field: "proxies")
        }
        if let groups = parseSequenceOverride(input.groupsOverride) {
            applySequence(groups, to: &config, field: "proxy-groups")
        }
    }

    static func applySequence(_ override: SequenceOverride, to config: inout YAMLValue, field: String) {
        let deleteSet = Set(override.delete)
        var existing = config[field]?.arrayValue ?? []
        if !deleteSet.isEmpty {
            existing = existing.filter { item in
                guard let name = itemName(item) else { return true }
                return !deleteSet.contains(name)
            }
        }
        var updated = override.prepend
        updated.append(contentsOf: existing)
        updated.append(contentsOf: override.append)
        config[field] = .array(updated)

        guard field == "proxies" else { return }
        let addedNames: [String] = (override.prepend + override.append).compactMap { itemName($0) }
        guard var groups = config["proxy-groups"]?.arrayValue else { return }
        var appendedToSelector = false
        for index in groups.indices {
            guard var group = groups[index].objectValue else { continue }
            let originalValue = group["proxies"]
            var groupProxies: [YAMLValue]?
            if let array = originalValue?.arrayValue {
                if !deleteSet.isEmpty {
                    groupProxies = array.filter { member in
                        if let name = member.stringValue { return !deleteSet.contains(name) }
                        return true
                    }
                } else {
                    groupProxies = array
                }
            } else {
                groupProxies = nil
            }

            if !appendedToSelector && !addedNames.isEmpty && isSelectorGroup(group) {
                var seen = Set<String>()
                var merged: [YAMLValue] = []
                for name in addedNames where seen.insert(name).inserted {
                    merged.append(.string(name))
                }
                for member in groupProxies ?? [] {
                    if let name = member.stringValue {
                        if !seen.insert(name).inserted { continue }
                    }
                    merged.append(member)
                }
                group["proxies"] = .array(merged)
                appendedToSelector = true
            } else if let groupProxies {
                group["proxies"] = .array(groupProxies)
            }
            groups[index] = .object(group)
        }
        config["proxy-groups"] = .array(groups)
    }
}

// MARK: - Default config merge and builtin enhancements

private extension ConfigRenderer {
    static func mergeClashConfig(_ config: inout YAMLValue, clashConfig: ClashConfig, verge: VergeConfig) {
        for (key, value) in clashConfig.mapping {
            if key == "tun" {
                if let patch = value.objectValue {
                    var tun = config["tun"]?.objectValue ?? [:]
                    for (tunKey, tunValue) in patch where !tunValue.isNull {
                        tun[tunKey] = tunValue
                    }
                    config["tun"] = .object(tun)
                }
                continue
            }
            if key == "socks-port" && !verge.vergeSocksEnabled {
                config[key] = nil
                continue
            }
            if key == "port" && !verge.vergeHttpEnabled {
                config[key] = nil
                continue
            }
            if key == "redir-port" && !verge.vergeRedirEnabled {
                config[key] = nil
                continue
            }
            if key == "tproxy-port" {
                config[key] = nil
                continue
            }
            if key == "external-controller" {
                config[key] = verge.enableExternalController ? value : .string("")
                continue
            }
            config[key] = value
        }
        if !verge.vergeSocksEnabled { config["socks-port"] = nil }
        if !verge.vergeHttpEnabled { config["port"] = nil }
        if !verge.vergeRedirEnabled { config["redir-port"] = nil }
        config["tproxy-port"] = nil
        if !verge.enableExternalController {
            config["external-controller"] = .string("")
        }
    }

    static func applyBuiltinEnhanced(_ config: inout YAMLValue) {
        config = lowercaseTopLevelKeys(config)
        guard case .object(var map) = config, var proxies = map["proxies"]?.arrayValue else { return }
        var changed = false
        for index in proxies.indices {
            guard var proxy = proxies[index].objectValue else { continue }
            let type = proxy["type"]?.stringValue?.lowercased() ?? ""
            guard type == "hysteria" else { continue }
            if case .string(let alpn)? = proxy["alpn"] {
                proxy["alpn"] = .array([.string(alpn)])
                proxies[index] = .object(proxy)
                changed = true
            }
        }
        if changed {
            map["proxies"] = .array(proxies)
            config = .object(map)
        }
    }

    static func ensureFakeIPRange6(_ dns: inout [String: YAMLValue]) {
        let ipv6 = dns["ipv6"]?.boolValue ?? false
        let enhanced = dns["enhanced-mode"]?.stringValue
        let isFakeIP = enhanced == nil || enhanced == "fake-ip"
        let range6 = dns["fake-ip-range6"]?.stringValue
        let missing = range6 == nil || range6!.trimmingCharacters(in: .whitespaces).isEmpty
        if ipv6 && isFakeIP && missing {
            dns["fake-ip-range6"] = .string("2001:2::0/64")
        }
    }

    static func applyTunMode(_ config: inout YAMLValue, enable: Bool) {
        var tun = config["tun"]?.objectValue ?? [:]
        if enable {
            var dns = config["dns"]?.objectValue ?? [:]
            let ipv6 = config["ipv6"]?.boolValue ?? false
            let currentMode = dns["enhanced-mode"]?.stringValue ?? "fake-ip"
            if currentMode == "fake-ip" {
                dns["enable"] = .bool(true)
                dns["ipv6"] = .bool(ipv6)
                if dns["enhanced-mode"] == nil {
                    dns["enhanced-mode"] = .string("fake-ip")
                }
                if dns["fake-ip-range"] == nil {
                    dns["fake-ip-range"] = .string("198.18.0.1/16")
                }
                ensureFakeIPRange6(&dns)
            }
            config["dns"] = .object(dns)
        }
        tun["enable"] = .bool(enable)
        config["tun"] = .object(tun)
    }

    static func isDNSSettingSet(_ value: YAMLValue) -> Bool {
        switch value {
        case .null:
            return false
        case .bool(let on):
            return on
        case .string(let text):
            return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .array(let items):
            return !items.isEmpty
        case .object(let map):
            return !map.isEmpty
        case .int, .double:
            return true
        }
    }

    static func mergeDNSConfig(_ config: inout YAMLValue, dnsConfig: YAMLValue) -> [String: YAMLValue] {
        guard var dnsConfigMap = dnsConfig.objectValue else { return [:] }
        var applied: [String: YAMLValue] = [:]
        if let hostsValue = dnsConfigMap.removeValue(forKey: "hosts") {
            if let hosts = hostsValue.objectValue, !hosts.isEmpty {
                applied["hosts"] = .object(hosts)
                config["hosts"] = .object(hosts)
            }
        }
        var dnsOverride: [String: YAMLValue]?
        if let dnsRoot = dnsConfigMap["dns"] {
            dnsOverride = dnsRoot.objectValue
        } else {
            dnsOverride = dnsConfigMap
        }
        if let override = dnsOverride {
            var filtered: [String: YAMLValue] = [:]
            for (key, value) in override where isDNSSettingSet(value) {
                filtered[key] = value
            }
            if !filtered.isEmpty {
                applied["dns"] = .object(filtered)
            }
            var dns = config["dns"]?.objectValue ?? [:]
            for (key, value) in filtered {
                dns[key] = value
            }
            ensureFakeIPRange6(&dns)
            config["dns"] = .object(dns)
        }
        return applied
    }
}

// MARK: - Authoritative fields

private extension ConfigRenderer {
    static func lowercaseTopLevelKeys(_ value: YAMLValue) -> YAMLValue {
        guard case .object(let map) = value else { return value }
        var result: [String: YAMLValue] = [:]
        for key in map.keys.sorted() {
            guard let entry = map[key] else { continue }
            let lower = key.lowercased()
            // When a script (or merge) writes a differently-cased variant of an
            // existing key, the newer variant must win so authoritative-key
            // enforcement can detect and discard the attempted override.
            if result[lower] == nil || key != lower {
                result[lower] = entry
            }
        }
        return .object(result)
    }

    static func normalizedForComparison(_ value: YAMLValue) -> YAMLValue {
        switch value {
        case .double(let number):
            let maxSafe = 9_007_199_254_740_991.0
            if number.isFinite, number.rounded() == number, abs(number) <= maxSafe {
                return .int(Int(number))
            }
            return value
        case .array(let items):
            return .array(items.map { normalizedForComparison($0) })
        case .object(let map):
            return .object(map.mapValues { normalizedForComparison($0) })
        default:
            return value
        }
    }

    static func valuesEquivalent(_ lhs: YAMLValue?, _ rhs: YAMLValue?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case (let left?, let right?):
            return normalizedForComparison(left) == normalizedForComparison(right)
        default:
            return false
        }
    }

    static func captureAuthoritative(
        config: YAMLValue,
        appliedDNS: [String: YAMLValue]
    ) -> CVAuthoritativeFields {
        var controlPlane: [String: YAMLValue] = [:]
        for key in cvControlPlaneKeys {
            if let value = config[key] {
                controlPlane[key] = value
            }
        }
        let guiKeys = ["enable"] + cvTunGuiKeys
        let derivedTun = config["tun"]?.objectValue ?? [:]
        var tunKeys: [String] = []
        var tunValues: [String: YAMLValue] = [:]
        for key in guiKeys {
            if let value = derivedTun[key] {
                tunKeys.append(key)
                tunValues[key] = value
            }
        }
        let dns = appliedDNS["dns"]?.objectValue ?? [:]
        let hosts = appliedDNS["hosts"]
        return CVAuthoritativeFields(
            controlPlane: controlPlane,
            tunKeys: tunKeys,
            tunValues: tunValues,
            dns: dns,
            hosts: hosts
        )
    }

    static func enforceAuthoritative(_ config: inout YAMLValue, auth: CVAuthoritativeFields) -> [String] {
        var discarded: [String] = []

        for key in cvControlPlaneKeys {
            let expected = auth.controlPlane[key]
            let current = config[key]
            if !valuesEquivalent(current, expected) {
                discarded.append(key)
            }
            if let expected {
                config[key] = expected
            } else {
                config[key] = nil
            }
        }

        if !auth.tunKeys.isEmpty {
            let currentTun = config["tun"]?.objectValue
            var tun = currentTun ?? [:]
            for key in auth.tunKeys {
                guard let expected = auth.tunValues[key] else { continue }
                let current = currentTun?[key]
                if !valuesEquivalent(current, expected) {
                    discarded.append("tun.\(key)")
                }
                tun[key] = expected
            }
            config["tun"] = .object(tun)
        }

        if !auth.dns.isEmpty {
            let currentDNS = config["dns"]?.objectValue
            var dns = currentDNS ?? [:]
            for key in auth.dns.keys.sorted() {
                guard let expected = auth.dns[key] else { continue }
                let current = currentDNS?[key]
                if !valuesEquivalent(current, expected) {
                    discarded.append("dns.\(key)")
                }
                dns[key] = expected
            }
            config["dns"] = .object(dns)
        }

        if let hosts = auth.hosts {
            let current = config["hosts"]
            if !valuesEquivalent(current, hosts) {
                discarded.append("hosts")
            }
            config["hosts"] = hosts
        }

        return discarded
    }

    static func recordDiscarded(
        _ keys: [String],
        into discardedKeys: inout [String],
        seen: inout Set<String>
    ) -> [ScriptLogEntry] {
        var local = Set<String>()
        var entries: [ScriptLogEntry] = []
        for key in keys where local.insert(key).inserted {
            if seen.insert(key).inserted {
                discardedKeys.append(key)
            }
            entries.append(ScriptLogEntry(
                level: "warn",
                message: "`\(key)` is managed by Settings; the value written here was discarded"
            ))
        }
        return entries
    }
}

// MARK: - Merge and script application

private extension ConfigRenderer {
    static func deepMerge(base: YAMLValue, overlay: YAMLValue) -> YAMLValue {
        if case .object(var baseMap) = base, case .object(let overlayMap) = overlay {
            for (key, value) in overlayMap {
                if let existing = baseMap[key] {
                    baseMap[key] = deepMerge(base: existing, overlay: value)
                } else {
                    baseMap[key] = value
                }
            }
            return .object(baseMap)
        }
        return overlay
    }

    static func applyMerge(_ config: inout YAMLValue, merge: YAMLValue) {
        guard let mergeMap = merge.objectValue else { return }
        guard case .object(var base) = config else { return }
        for rawKey in mergeMap.keys.sorted() {
            guard let value = mergeMap[rawKey] else { continue }
            let key = rawKey.lowercased()
            if key == "hosts" {
                base[key] = value
            } else if key == "dns",
                      let existing = base[key]?.objectValue,
                      let overlay = value.objectValue {
                var dns = existing
                for (dnsKey, dnsValue) in overlay {
                    dns[dnsKey] = dnsValue
                }
                base[key] = .object(dns)
            } else if let existing = base[key] {
                base[key] = deepMerge(base: existing, overlay: value)
            } else {
                base[key] = value
            }
        }
        config = .object(base)
    }

    static func isIdentityScript(_ source: String) -> Bool {
        let normalized = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.isEmpty { return true }
        let template = ClashDefaults.itemScriptTemplate
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized == template
    }

    static func applyScript(
        _ config: inout YAMLValue,
        script: String,
        profileName: String,
        logs: inout [ScriptLogEntry]
    ) {
        if isIdentityScript(script) {
            config = lowercaseTopLevelKeys(config)
            return
        }
        let input = lowercaseTopLevelKeys(config)
        let outcome = evaluateScript(script, profileName: profileName, config: input)
        logs.append(contentsOf: outcome.logs)
        if let error = outcome.error {
            logs.append(ScriptLogEntry(level: "exception", message: error))
            return
        }
        guard let result = outcome.result else {
            logs.append(ScriptLogEntry(level: "exception", message: "main function should return object"))
            return
        }
        config = lowercaseTopLevelKeys(result)
    }

    static func evaluateScript(
        _ source: String,
        profileName: String,
        config: YAMLValue
    ) -> (result: YAMLValue?, logs: [ScriptLogEntry], error: String?) {
        if scriptRunnerURL() != nil {
            let outcome = runScriptRunner([
                "action": "run",
                "script": source,
                "config": config.anyValue,
                "profileName": profileName,
            ])
            let logs = scriptLogs(from: outcome.response)
            if outcome.timedOut {
                return (nil, logs, "Script execution timed out after 5 seconds")
            }
            guard outcome.launchError == nil, let response = outcome.response else {
                return (nil, logs, "Script runner failed: \(outcome.launchError ?? "no response")")
            }
            if response["ok"] as? Bool == true, let rawConfig = response["config"] {
                let value = YAMLValue(any: rawConfig)
                if case .object = value {
                    return (value, logs, nil)
                }
                return (nil, logs, "main function should return object")
            }
            return (nil, logs, response["error"] as? String ?? "Script execution failed")
        }
        let box = CVScriptLogBox()
        guard let context = JSContext() else {
            return (nil, [], "Unable to create JavaScript context")
        }

        let logBlock: @convention(block) (JSValue?, JSValue?) -> Void = { levelValue, messageValue in
            let level = levelValue?.toString() ?? "log"
            let message = messageValue?.toString() ?? ""
            box.append(level: level, message: message)
        }
        context.setObject(
            unsafeBitCast(logBlock, to: AnyObject.self),
            forKeyedSubscript: "__verge_log__" as NSString
        )

        let consoleSetup = """
        var console = Object.freeze((function() {
          function format(v) {
            if (typeof v === 'string') return v;
            if (typeof v === 'undefined') return 'undefined';
            if (typeof v === 'function') return String(v);
            try {
              var s = JSON.stringify(v, null, 2);
              return s === undefined ? String(v) : s;
            } catch (e) { return String(v); }
          }
          function emit(level, args) {
            var parts = [];
            for (var i = 0; i < args.length; i++) parts.push(format(args[i]));
            __verge_log__(level, parts.join(' '));
          }
          return {
            log: function() { emit('log', arguments); },
            info: function() { emit('info', arguments); },
            warn: function() { emit('warn', arguments); },
            error: function() { emit('error', arguments); },
            debug: function() { emit('debug', arguments); },
            table: function() { emit('table', arguments); }
          };
        })());
        """

        func captureException() -> String? {
            guard let exception = context.exception else { return nil }
            context.exception = nil
            let text = exception.toString() ?? ""
            return text.isEmpty ? "Script execution failed" : text
        }

        func failure(_ message: String) -> (YAMLValue?, [ScriptLogEntry], String?) {
            (nil, box.entries, message)
        }

        return withExtendedLifetime(logBlock) {
            guard let jsonData = try? config.jsonData(pretty: false),
                  let jsonString = String(data: jsonData, encoding: .utf8) else {
                return failure("Failed to serialize configuration for script")
            }
            context.setObject(jsonString as NSString, forKeyedSubscript: "__verge_config_json__" as NSString)
            context.setObject(profileName as NSString, forKeyedSubscript: "__verge_profile_name__" as NSString)

            _ = context.evaluateScript(consoleSetup)
            if let error = captureException() { return failure(error) }

            _ = context.evaluateScript("var __verge_config__ = JSON.parse(__verge_config_json__);")
            if let error = captureException() { return failure(error) }

            _ = context.evaluateScript(source)
            if let error = captureException() { return failure(error) }

            let typeResult = context.evaluateScript("typeof main === 'function'")
            if let error = captureException() { return failure(error) }
            guard typeResult?.toBool() == true else {
                return failure("main function not found")
            }

            let resultValue = context.evaluateScript(
                "JSON.stringify(main(__verge_config__, __verge_profile_name__))"
            )
            if let error = captureException() { return failure(error) }
            guard let resultValue,
                  !resultValue.isUndefined,
                  !resultValue.isNull,
                  resultValue.isString,
                  let resultJSON = resultValue.toString() else {
                return failure("main function should return object")
            }
            guard let data = resultJSON.data(using: .utf8) else {
                return failure("main function should return object")
            }
            let parsed: YAMLValue
            do {
                parsed = try YAMLValue.parseJSON(data)
            } catch {
                return failure("main function should return object")
            }
            guard case .object = parsed else {
                return failure("main function should return object")
            }
            return (parsed, box.entries, nil)
        }
    }
}

// MARK: - Post processing

private extension ConfigRenderer {
    static func applyNativeDNSDefault(_ config: inout YAMLValue) {
        guard let dns = config["dns"]?.objectValue,
              dns["enable"]?.boolValue == true,
              dns["enhanced-mode"]?.stringValue == "fake-ip",
              var tun = config["tun"]?.objectValue,
              tun["enable"]?.boolValue == true else { return }
        let mode = tun["dns-mode"]
        if mode == nil || mode?.stringValue == "" {
            tun["dns-mode"] = .string("native")
            config["tun"] = .object(tun)
        }
    }

    static func ensureTunDefaultMtu(_ config: inout YAMLValue) {
        guard var tun = config["tun"]?.objectValue else { return }
        let mtu = tun["mtu"]
        if mtu == nil || mtu?.isNull == true {
            tun["mtu"] = .int(1500)
            config["tun"] = .object(tun)
        }
    }

    static func cleanupProxyGroups(_ config: inout YAMLValue) {
        var proxyNames = Set<String>()
        if let items = config["proxies"]?.arrayValue {
            for item in items {
                if let map = item.objectValue, let name = map["name"]?.stringValue {
                    proxyNames.insert(name)
                } else if let name = item.stringValue {
                    proxyNames.insert(name)
                }
            }
        }
        var groupNames = Set<String>()
        if let groups = config["proxy-groups"]?.arrayValue {
            for item in groups {
                if let map = item.objectValue, let name = map["name"]?.stringValue {
                    groupNames.insert(name)
                }
            }
        }
        let providerNames = Set(config["proxy-providers"]?.objectValue?.keys.map { String($0) } ?? [])
        var allowed = proxyNames
        allowed.formUnion(groupNames)
        allowed.formUnion(providerNames)
        allowed.formUnion(cvBuiltinPolicies)

        guard var groups = config["proxy-groups"]?.arrayValue else { return }
        for index in groups.indices {
            guard var group = groups[index].objectValue else { continue }
            var hasValidProvider = false
            if let uses = group["use"]?.arrayValue {
                var filtered: [YAMLValue] = []
                for provider in uses {
                    guard let name = provider.stringValue else { continue }
                    let exists = providerNames.contains(name)
                    hasValidProvider = hasValidProvider || exists
                    if exists { filtered.append(.string(name)) }
                }
                group["use"] = .array(filtered)
            }
            if let members = group["proxies"]?.arrayValue {
                let filtered = members.filter { member in
                    if let name = member.stringValue {
                        return allowed.contains(name) || hasValidProvider
                    }
                    return true
                }
                group["proxies"] = .array(filtered)
            }
            groups[index] = .object(group)
        }
        config["proxy-groups"] = .array(groups)
    }

    static func sanitizeTunnelsProxy(_ config: inout YAMLValue) {
        guard var tunnels = config["tunnels"]?.arrayValue else { return }
        func tunnelProxy(_ tunnel: [String: YAMLValue]) -> String? {
            guard let proxy = tunnel["proxy"]?.stringValue, proxy != "DIRECT", proxy != "REJECT" else {
                return nil
            }
            return proxy
        }
        guard tunnels.contains(where: { tunnel in
            guard let map = tunnel.objectValue else { return false }
            return tunnelProxy(map) != nil
        }) else { return }

        var valid = Set<String>()
        for key in ["proxies", "proxy-groups"] {
            if let items = config[key]?.arrayValue {
                for item in items {
                    if let map = item.objectValue, let name = map["name"]?.stringValue, !name.isEmpty {
                        valid.insert(name)
                    }
                }
            }
        }

        var changed = false
        for index in tunnels.indices {
            guard var tunnel = tunnels[index].objectValue else { continue }
            if let proxy = tunnelProxy(tunnel), !valid.contains(proxy) {
                tunnel.removeValue(forKey: "proxy")
                tunnels[index] = .object(tunnel)
                changed = true
            }
        }
        if changed {
            config["tunnels"] = .array(tunnels)
        }
    }
}

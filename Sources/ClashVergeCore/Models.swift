import Foundation

// MARK: - Shared constants

public enum ClashDefaults {
    public static let mixedPort = 7897
    public static let socksPort = 7898
    public static let httpPort = 7899
    public static let redirPort = 7895
    public static let controllerHost = "127.0.0.1"
    public static let controllerPort = 9097
    public static let controllerAddress = "\(controllerHost):\(controllerPort)"
    public static let defaultBypass = "127.0.0.1,192.168.0.0/16,10.0.0.0/8,172.16.0.0/12,localhost,*.local,*.crashlytics.com,<local>"
    public static let latencyTestURL = "https://www.gstatic.com/generate_204"
    public static let latencyTimeout = 5000
    public static let appVersion = "2.6.1-native"
    public static let itemLocalTemplate = """
    # Profile Template for Clash Verge

    proxies: []

    proxy-groups: []

    rules: []
    """
    public static let itemMergeTemplate = """
    # Profile Enhancement Merge Template for Clash Verge

    profile:
      store-selected: true
    """
    public static let itemScriptTemplate = """
    // Define main function (script entry)

    function main(config, profileName) {
      return config;
    }
    """
    public static let itemSequenceTemplate = """
    # Profile Enhancement Template for Clash Verge

    prepend: []

    append: []

    delete: []
    """
}

public enum ProfileUpdateLimits {
    /// One year; keeps `updated + interval * 60` far away from integer overflow.
    public static let maxIntervalMinutes = 525_600
}

public enum ClashMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case rule
    case global
    case direct

    public var id: String { rawValue }
    public var titleKey: String { "home.components.clashMode.labels.\(rawValue)" }
    public var descriptionKey: String { "home.components.clashMode.descriptions.\(rawValue)" }
    public var systemImage: String {
        switch self {
        case .rule: return "arrow.triangle.branch"
        case .global: return "globe"
        case .direct: return "arrow.right"
        }
    }
}

public enum ThemeMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case system, light, dark
    public var id: String { rawValue }
}

public enum AppPage: String, CaseIterable, Codable, Sendable, Identifiable {
    case home
    case proxies
    case profiles
    case connections
    case rules
    case logs
    case unlock
    case settings

    public var id: String { rawValue }
    public var path: String { rawValue == "home" ? "/" : "/\(rawValue)" }
    public var titleKey: String { "layout.components.navigation.tabs.\(rawValue)" }
    public var systemImage: String {
        switch self {
        case .home: return "house"
        case .proxies: return "point.3.connected.trianglepath.dotted"
        case .profiles: return "doc.on.doc"
        case .connections: return "network"
        case .rules: return "arrow.triangle.branch"
        case .logs: return "text.alignleft"
        case .unlock: return "lock.open"
        case .settings: return "gearshape"
        }
    }

    public static func page(forPath path: String) -> AppPage {
        switch path {
        case "/proxies": return .proxies
        case "/profiles": return .profiles
        case "/connections": return .connections
        case "/rules": return .rules
        case "/logs": return .logs
        case "/unlock": return .unlock
        case "/settings": return .settings
        default: return .home
        }
    }
}

public enum CoreRunState: Equatable, Sendable {
    case stopped
    case starting
    case running
    case stopping
    case failed(String)
}

public enum ProfileItemType: String, Codable, Sendable, CaseIterable {
    case remote
    case local
    case merge
    case script
    case rules
    case proxies
    case groups
}

// MARK: - Verge settings

public struct UnlockTestItem: Codable, Equatable, Sendable, Identifiable {
    public var uid: String
    public var name: String
    public var icon: String?
    public var url: String

    public var id: String { uid }

    public init(uid: String = UUID().uuidString, name: String, icon: String? = nil, url: String) {
        self.uid = uid
        self.name = name
        self.icon = icon
        self.url = url
    }
}

public struct VergeThemeSettings: Equatable, Sendable {
    public var primaryColor: String?
    public var secondaryColor: String?
    public var primaryText: String?
    public var secondaryText: String?
    public var infoColor: String?
    public var errorColor: String?
    public var warningColor: String?
    public var successColor: String?
    public var fontFamily: String?

    public init() {}

    init(yaml: YAMLValue?) {
        guard let map = yaml?.objectValue else { return }
        primaryColor = map["primary_color"]?.stringValue
        secondaryColor = map["secondary_color"]?.stringValue
        primaryText = map["primary_text"]?.stringValue
        secondaryText = map["secondary_text"]?.stringValue
        infoColor = map["info_color"]?.stringValue
        errorColor = map["error_color"]?.stringValue
        warningColor = map["warning_color"]?.stringValue
        successColor = map["success_color"]?.stringValue
        fontFamily = map["font_family"]?.stringValue
    }

    func yaml() -> YAMLValue {
        var map: [String: YAMLValue] = [:]
        if let primaryColor { map["primary_color"] = .string(primaryColor) }
        if let secondaryColor { map["secondary_color"] = .string(secondaryColor) }
        if let primaryText { map["primary_text"] = .string(primaryText) }
        if let secondaryText { map["secondary_text"] = .string(secondaryText) }
        if let infoColor { map["info_color"] = .string(infoColor) }
        if let errorColor { map["error_color"] = .string(errorColor) }
        if let warningColor { map["warning_color"] = .string(warningColor) }
        if let successColor { map["success_color"] = .string(successColor) }
        if let fontFamily { map["font_family"] = .string(fontFamily) }
        return .object(map)
    }
}

public struct TailscaleSettings: Equatable, Sendable {
    public var enabled: Bool = false
    public var hostname: String = ""
    public var exitNodeMode: String = "off"
    public var exitNode: String = ""
    public var acceptRoutes: Bool = true
    public init() {}

    init(yaml: YAMLValue?) {
        guard let map = yaml?.objectValue else { return }
        enabled = map["enabled"]?.boolValue ?? false
        hostname = map["hostname"]?.stringValue ?? ""
        exitNodeMode = map["exit_node_mode"]?.stringValue ?? "off"
        exitNode = map["exit_node"]?.stringValue ?? ""
        acceptRoutes = map["accept_routes"]?.boolValue ?? true
    }

    func yaml() -> YAMLValue {
        .object([
            "enabled": .bool(enabled),
            "hostname": .string(hostname),
            "exit_node_mode": .string(exitNodeMode),
            "exit_node": .string(exitNode),
            "accept_routes": .bool(acceptRoutes),
        ])
    }
}

/// The user-facing application settings stored in `verge.yaml`.
///
/// Unknown keys are kept in `extra` so files written by other Clash Verge versions survive a round trip.
public struct VergeConfig: Equatable, Sendable {
    public var appLogLevel: String = "info"
    public var appLogMaxSize: Int = 128
    public var appLogMaxCount: Int = 8
    public var language: String = "en"
    public var themeMode: ThemeMode = .system
    public var trayEvent: String = "main_window"
    public var envType: String = "bash"
    public var startPage: String = "/"
    public var startupScript: String = ""
    public var trafficGraph: Bool = true
    public var enableMemoryUsage: Bool = true
    public var enableGroupIcon: Bool = true
    public var pauseRenderTrafficStatsOnBlur: Bool = true
    public var trayIcon: String = "monochrome"
    public var collapseNavbar: Bool = false
    public var enableTunMode: Bool = false
    public var enableAutoLaunch: Bool = false
    public var enableSilentStart: Bool = false
    public var enableSystemProxy: Bool = false
    public var enableProxyGuard: Bool = false
    public var enableBypassCheck: Bool = true
    public var enableDnsSettings: Bool = false
    public var profileDnsSettings: [String: Bool] = [:]
    public var useDefaultBypass: Bool = true
    public var systemProxyBypass: String = ""
    public var proxyGuardDuration: Int = 30
    public var proxyAutoConfig: Bool = false
    public var pacFileContent: String = ""
    public var proxyHost: String = "127.0.0.1"
    public var themeSetting: VergeThemeSettings = .init()
    public static let defaultWebUIList: [String] = [
        "https://metacubex.github.io/metacubexd/#/setup?hostname=%host&port=%port&secret=%secret",
        "https://yacd.metacubex.one/?hostname=%host&port=%port&secret=%secret",
        "https://board.zash.run.place/#/setup?hostname=%host&port=%port&secret=%secret",
    ]
    public var webUIList: [String] = VergeConfig.defaultWebUIList
    public var clashCore: String = "verge-mihomo"
    public var hotkeys: [String] = []
    public var enableGlobalHotkey: Bool = true
    public var homeCards: [String: Bool] = [:]
    public var autoCloseConnection: Bool = true
    public var autoSwitchSelectorGroup: Bool = true
    public var autoCheckUpdate: Bool = true
    public var defaultLatencyTest: String = ClashDefaults.latencyTestURL
    public var defaultLatencyTimeout: Int = ClashDefaults.latencyTimeout
    public var enableAutoDelayDetection: Bool = false
    public var autoDelayDetectionIntervalMinutes: Int = 10
    public var enableBuiltinEnhanced: Bool = true
    public var proxyLayoutColumn: Int = 0
    public var testList: [UnlockTestItem] = []
    public var autoLogClean: Int = 2
    public var enableAutoBackupSchedule: Bool = false
    public var autoBackupIntervalHours: Int = 24
    public var autoBackupOnChange: Bool = true
    public var vergeRedirPort: Int = ClashDefaults.redirPort
    public var vergeRedirEnabled: Bool = false
    public var vergeMixedPort: Int = ClashDefaults.mixedPort
    public var vergeSocksPort: Int = ClashDefaults.socksPort
    public var vergeSocksEnabled: Bool = false
    public var vergePort: Int = ClashDefaults.httpPort
    public var vergeHttpEnabled: Bool = false
    public var enableTraySpeed: Bool = false
    public var trayProxyGroupsDisplayMode: String = "default"
    public var trayInlineOutboundModes: Bool = false
    public var enableAutoLightWeightMode: Bool = false
    public var autoLightWeightMinutes: Int = 10
    public var enableHoverJumpNavigator: Bool = true
    public var hoverJumpNavigatorDelay: Int = 280
    public var enableExternalController: Bool = false
    public var webdavURL: String = ""
    public var webdavUsername: String = ""
    public var tailscale: TailscaleSettings = .init()
    public var extra: [String: YAMLValue] = [:]

    public init() {}

    public init(yaml: YAMLValue?) {
        guard let map = yaml?.objectValue else { return }
        func string(_ key: String, _ fallback: String) -> String { map[key]?.stringValue ?? fallback }
        func bool(_ key: String, _ fallback: Bool) -> Bool { map[key]?.boolValue ?? fallback }
        func int(_ key: String, _ fallback: Int) -> Int { map[key]?.intValue ?? fallback }

        appLogLevel = string("app_log_level", appLogLevel)
        appLogMaxSize = int("app_log_max_size", appLogMaxSize)
        appLogMaxCount = int("app_log_max_count", appLogMaxCount)
        language = string("language", language)
        themeMode = ThemeMode(rawValue: string("theme_mode", themeMode.rawValue)) ?? .system
        trayEvent = string("tray_event", trayEvent)
        envType = string("env_type", envType)
        startPage = string("start_page", startPage)
        if startPage == "/home" { startPage = "/" }
        startupScript = string("startup_script", startupScript)
        trafficGraph = bool("traffic_graph", trafficGraph)
        enableMemoryUsage = bool("enable_memory_usage", enableMemoryUsage)
        enableGroupIcon = bool("enable_group_icon", enableGroupIcon)
        pauseRenderTrafficStatsOnBlur = bool("pause_render_traffic_stats_on_blur", pauseRenderTrafficStatsOnBlur)
        trayIcon = string("tray_icon", trayIcon)
        collapseNavbar = bool("collapse_navbar", collapseNavbar)
        enableTunMode = bool("enable_tun_mode", enableTunMode)
        enableAutoLaunch = bool("enable_auto_launch", enableAutoLaunch)
        enableSilentStart = bool("enable_silent_start", enableSilentStart)
        enableSystemProxy = bool("enable_system_proxy", enableSystemProxy)
        enableProxyGuard = bool("enable_proxy_guard", enableProxyGuard)
        enableBypassCheck = bool("enable_bypass_check", enableBypassCheck)
        enableDnsSettings = bool("enable_dns_settings", enableDnsSettings)
        if let values = map["profile_dns_settings"]?.objectValue {
            profileDnsSettings = values.reduce(into: [:]) { result, pair in
                if let enabled = pair.value.objectValue?["enabled"]?.boolValue ?? pair.value.boolValue {
                    result[pair.key] = enabled
                }
            }
        }
        useDefaultBypass = bool("use_default_bypass", useDefaultBypass)
        systemProxyBypass = string("system_proxy_bypass", systemProxyBypass)
        proxyGuardDuration = int("proxy_guard_duration", proxyGuardDuration)
        proxyAutoConfig = bool("proxy_auto_config", proxyAutoConfig)
        pacFileContent = string("pac_file_content", pacFileContent)
        proxyHost = string("proxy_host", proxyHost)
        themeSetting = VergeThemeSettings(yaml: map["theme_setting"])
        webUIList = map["web_ui_list"]?.arrayValue?.compactMap(\.stringValue) ?? webUIList
        clashCore = string("clash_core", clashCore)
        if !["verge-mihomo", "verge-mihomo-alpha"].contains(clashCore) { clashCore = "verge-mihomo" }
        hotkeys = map["hotkeys"]?.arrayValue?.compactMap(\.stringValue) ?? hotkeys
        enableGlobalHotkey = bool("enable_global_hotkey", enableGlobalHotkey)
        if let cards = map["home_cards"]?.objectValue {
            homeCards = cards.compactMapValues(\.boolValue)
        }
        autoCloseConnection = bool("auto_close_connection", autoCloseConnection)
        autoSwitchSelectorGroup = bool("auto_switch_selector_group", autoSwitchSelectorGroup)
        autoCheckUpdate = bool("auto_check_update", autoCheckUpdate)
        defaultLatencyTest = string("default_latency_test", defaultLatencyTest)
        defaultLatencyTimeout = int("default_latency_timeout", defaultLatencyTimeout)
        enableAutoDelayDetection = bool("enable_auto_delay_detection", enableAutoDelayDetection)
        autoDelayDetectionIntervalMinutes = max(1, int("auto_delay_detection_interval_minutes", autoDelayDetectionIntervalMinutes))
        enableBuiltinEnhanced = bool("enable_builtin_enhanced", enableBuiltinEnhanced)
        proxyLayoutColumn = int("proxy_layout_column", proxyLayoutColumn)
        if let list = map["test_list"]?.arrayValue {
            testList = list.compactMap { value in
                guard let item = value.objectValue, let url = item["url"]?.stringValue else { return nil }
                return UnlockTestItem(
                    uid: item["uid"]?.stringValue ?? UUID().uuidString,
                    name: item["name"]?.stringValue ?? url,
                    icon: item["icon"]?.stringValue,
                    url: url
                )
            }
        }
        autoLogClean = int("auto_log_clean", autoLogClean)
        enableAutoBackupSchedule = bool("enable_auto_backup_schedule", enableAutoBackupSchedule)
        autoBackupIntervalHours = min(max(1, int("auto_backup_interval_hours", autoBackupIntervalHours)), 24 * 365)
        autoBackupOnChange = bool("auto_backup_on_change", autoBackupOnChange)
        vergeRedirPort = int("verge_redir_port", vergeRedirPort)
        vergeRedirEnabled = bool("verge_redir_enabled", vergeRedirEnabled)
        vergeMixedPort = int("verge_mixed_port", vergeMixedPort)
        vergeSocksPort = int("verge_socks_port", vergeSocksPort)
        vergeSocksEnabled = bool("verge_socks_enabled", vergeSocksEnabled)
        vergePort = int("verge_port", vergePort)
        vergeHttpEnabled = bool("verge_http_enabled", vergeHttpEnabled)
        enableTraySpeed = bool("enable_tray_speed", enableTraySpeed)
        trayProxyGroupsDisplayMode = string("tray_proxy_groups_display_mode", trayProxyGroupsDisplayMode)
        trayInlineOutboundModes = bool("tray_inline_outbound_modes", trayInlineOutboundModes)
        enableAutoLightWeightMode = bool("enable_auto_light_weight_mode", enableAutoLightWeightMode)
        autoLightWeightMinutes = int("auto_light_weight_minutes", autoLightWeightMinutes)
        enableHoverJumpNavigator = bool("enable_hover_jump_navigator", enableHoverJumpNavigator)
        hoverJumpNavigatorDelay = int("hover_jump_navigator_delay", hoverJumpNavigatorDelay)
        enableExternalController = bool("enable_external_controller", enableExternalController)
        webdavURL = string("webdav_url", webdavURL)
        webdavUsername = string("webdav_username", webdavUsername)
        tailscale = TailscaleSettings(yaml: map["tailscale"])

        let known: Set<String> = [
            "app_log_level", "app_log_max_size", "app_log_max_count", "language", "theme_mode", "tray_event",
            "env_type", "start_page", "startup_script", "traffic_graph", "enable_memory_usage", "enable_group_icon",
            "pause_render_traffic_stats_on_blur", "tray_icon", "collapse_navbar", "enable_tun_mode",
            "enable_auto_launch", "enable_silent_start", "enable_system_proxy", "enable_proxy_guard",
            "enable_bypass_check", "enable_dns_settings", "profile_dns_settings", "use_default_bypass",
            "system_proxy_bypass", "proxy_guard_duration", "proxy_auto_config", "pac_file_content", "proxy_host",
            "theme_setting", "web_ui_list", "clash_core", "hotkeys", "enable_global_hotkey", "home_cards",
            "auto_close_connection", "auto_switch_selector_group", "auto_check_update", "default_latency_test",
            "default_latency_timeout", "enable_auto_delay_detection", "auto_delay_detection_interval_minutes",
            "enable_builtin_enhanced", "proxy_layout_column", "test_list", "auto_log_clean",
            "enable_auto_backup_schedule", "auto_backup_interval_hours", "auto_backup_on_change", "verge_redir_port",
            "verge_redir_enabled", "verge_mixed_port", "verge_socks_port", "verge_socks_enabled", "verge_port",
            "verge_http_enabled", "enable_tray_speed", "tray_proxy_groups_display_mode", "tray_inline_outbound_modes",
            "enable_auto_light_weight_mode", "auto_light_weight_minutes", "enable_hover_jump_navigator",
            "hover_jump_navigator_delay", "enable_external_controller", "webdav_url", "webdav_username",
            "webdav_password", "tailscale",
        ]
        extra = map.filter { !known.contains($0.key) }
    }

    public func yaml() -> YAMLValue {
        var map: [String: YAMLValue] = extra
        map["app_log_level"] = .string(appLogLevel)
        map["app_log_max_size"] = .int(appLogMaxSize)
        map["app_log_max_count"] = .int(appLogMaxCount)
        map["language"] = .string(language)
        map["theme_mode"] = .string(themeMode.rawValue)
        map["tray_event"] = .string(trayEvent)
        map["env_type"] = .string(envType)
        map["start_page"] = .string(startPage)
        map["startup_script"] = .string(startupScript)
        map["traffic_graph"] = .bool(trafficGraph)
        map["enable_memory_usage"] = .bool(enableMemoryUsage)
        map["enable_group_icon"] = .bool(enableGroupIcon)
        map["pause_render_traffic_stats_on_blur"] = .bool(pauseRenderTrafficStatsOnBlur)
        map["tray_icon"] = .string(trayIcon)
        map["collapse_navbar"] = .bool(collapseNavbar)
        map["enable_tun_mode"] = .bool(enableTunMode)
        map["enable_auto_launch"] = .bool(enableAutoLaunch)
        map["enable_silent_start"] = .bool(enableSilentStart)
        map["enable_system_proxy"] = .bool(enableSystemProxy)
        map["enable_proxy_guard"] = .bool(enableProxyGuard)
        map["enable_bypass_check"] = .bool(enableBypassCheck)
        map["enable_dns_settings"] = .bool(enableDnsSettings)
        let dnsMap = profileDnsSettings.reduce(into: [String: YAMLValue]()) { result, pair in
            result[pair.key] = .object(["enabled": .bool(pair.value)])
        }
        map["profile_dns_settings"] = .object(dnsMap)
        map["use_default_bypass"] = .bool(useDefaultBypass)
        map["system_proxy_bypass"] = .string(systemProxyBypass)
        map["proxy_guard_duration"] = .int(proxyGuardDuration)
        map["proxy_auto_config"] = .bool(proxyAutoConfig)
        map["pac_file_content"] = .string(pacFileContent)
        map["proxy_host"] = .string(proxyHost)
        map["theme_setting"] = themeSetting.yaml()
        map["web_ui_list"] = .array(webUIList.map { .string($0) })
        map["clash_core"] = .string(clashCore)
        map["hotkeys"] = .array(hotkeys.map { .string($0) })
        map["enable_global_hotkey"] = .bool(enableGlobalHotkey)
        map["home_cards"] = .object(homeCards.mapValues { .bool($0) })
        map["auto_close_connection"] = .bool(autoCloseConnection)
        map["auto_switch_selector_group"] = .bool(autoSwitchSelectorGroup)
        map["auto_check_update"] = .bool(autoCheckUpdate)
        map["default_latency_test"] = .string(defaultLatencyTest)
        map["default_latency_timeout"] = .int(defaultLatencyTimeout)
        map["enable_auto_delay_detection"] = .bool(enableAutoDelayDetection)
        map["auto_delay_detection_interval_minutes"] = .int(autoDelayDetectionIntervalMinutes)
        map["enable_builtin_enhanced"] = .bool(enableBuiltinEnhanced)
        map["proxy_layout_column"] = .int(proxyLayoutColumn)
        map["test_list"] = .array(testList.map { item in
            var entry: [String: YAMLValue] = ["uid": .string(item.uid), "name": .string(item.name), "url": .string(item.url)]
            if let icon = item.icon { entry["icon"] = .string(icon) }
            return .object(entry)
        })
        map["auto_log_clean"] = .int(autoLogClean)
        map["enable_auto_backup_schedule"] = .bool(enableAutoBackupSchedule)
        map["auto_backup_interval_hours"] = .int(autoBackupIntervalHours)
        map["auto_backup_on_change"] = .bool(autoBackupOnChange)
        map["verge_redir_port"] = .int(vergeRedirPort)
        map["verge_redir_enabled"] = .bool(vergeRedirEnabled)
        map["verge_mixed_port"] = .int(vergeMixedPort)
        map["verge_socks_port"] = .int(vergeSocksPort)
        map["verge_socks_enabled"] = .bool(vergeSocksEnabled)
        map["verge_port"] = .int(vergePort)
        map["verge_http_enabled"] = .bool(vergeHttpEnabled)
        map["enable_tray_speed"] = .bool(enableTraySpeed)
        map["tray_proxy_groups_display_mode"] = .string(trayProxyGroupsDisplayMode)
        map["tray_inline_outbound_modes"] = .bool(trayInlineOutboundModes)
        map["enable_auto_light_weight_mode"] = .bool(enableAutoLightWeightMode)
        map["auto_light_weight_minutes"] = .int(autoLightWeightMinutes)
        map["enable_hover_jump_navigator"] = .bool(enableHoverJumpNavigator)
        map["hover_jump_navigator_delay"] = .int(hoverJumpNavigatorDelay)
        map["enable_external_controller"] = .bool(enableExternalController)
        map["webdav_url"] = .string(webdavURL)
        map["webdav_username"] = .string(webdavUsername)
        map["tailscale"] = tailscale.yaml()
        return .object(map)
    }

    public mutating func setDNSOverride(enabled: Bool, profileUID: String?) {
        if let profileUID {
            profileDnsSettings[profileUID] = enabled
        } else {
            enableDnsSettings = enabled
        }
    }

    public func dnsOverrideEnabled(for profileUID: String?) -> Bool {
        if let profileUID, let saved = profileDnsSettings[profileUID] { return saved }
        return enableDnsSettings
    }
}

// MARK: - Clash core configuration

/// A lossless dictionary-backed view of the app-managed mihomo settings (`config.yaml`).
public struct ClashConfig: Equatable, Sendable {
    public var mapping: [String: YAMLValue]

    public init(mapping: [String: YAMLValue] = [:]) {
        self.mapping = mapping
    }

    public init(yaml: YAMLValue?) {
        var values = Self.template().mapping
        if let incoming = yaml?.objectValue {
            for (key, value) in incoming { values[key] = value }
        }
        self.mapping = values
        normalise()
    }

    public static func template() -> ClashConfig {
        let tun: [String: YAMLValue] = [
            "enable": .bool(false),
            "stack": .string("system"),
            "auto-route": .bool(true),
            "strict-route": .bool(false),
            "auto-detect-interface": .bool(true),
            "dns-hijack": .array([.string("any:53")]),
        ]
        return ClashConfig(mapping: [
            "redir-port": .int(ClashDefaults.redirPort),
            "mixed-port": .int(ClashDefaults.mixedPort),
            "socks-port": .int(ClashDefaults.socksPort),
            "port": .int(ClashDefaults.httpPort),
            "log-level": .string("info"),
            "allow-lan": .bool(false),
            "ipv6": .bool(true),
            "mode": .string(ClashMode.rule.rawValue),
            "external-controller": .string(ClashDefaults.controllerAddress),
            "secret": .string(Self.randomSecret()),
            "unified-delay": .bool(true),
            "tun": .object(tun),
        ])
    }

    private static func randomSecret() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(20).description
    }

    public subscript(key: String) -> YAMLValue? {
        get { mapping[key] }
        set { mapping[key] = newValue }
    }

    public subscript(bool key: String) -> Bool {
        get { mapping[key]?.boolValue ?? false }
        set { mapping[key] = .bool(newValue) }
    }

    public subscript(int key: String) -> Int {
        get { mapping[key]?.intValue ?? 0 }
        set { mapping[key] = .int(newValue) }
    }

    public subscript(string key: String) -> String {
        get { mapping[key]?.stringValue ?? "" }
        set { mapping[key] = .string(newValue) }
    }

    public var mixedPort: Int {
        get { Self.validPort(mapping["mixed-port"]?.intValue, fallback: ClashDefaults.mixedPort) }
        set { mapping["mixed-port"] = .int(Self.validPort(newValue, fallback: ClashDefaults.mixedPort)) }
    }
    public var socksPort: Int {
        get { Self.validPort(mapping["socks-port"]?.intValue, fallback: ClashDefaults.socksPort) }
        set { mapping["socks-port"] = .int(Self.validPort(newValue, fallback: ClashDefaults.socksPort)) }
    }
    public var httpPort: Int {
        get { Self.validPort(mapping["port"]?.intValue, fallback: ClashDefaults.httpPort) }
        set { mapping["port"] = .int(Self.validPort(newValue, fallback: ClashDefaults.httpPort)) }
    }
    public var redirPort: Int {
        get { Self.validPort(mapping["redir-port"]?.intValue, fallback: ClashDefaults.redirPort) }
        set { mapping["redir-port"] = .int(Self.validPort(newValue, fallback: ClashDefaults.redirPort)) }
    }
    public var mode: ClashMode {
        get { ClashMode(rawValue: (mapping["mode"]?.stringValue ?? "rule").lowercased()) ?? .rule }
        set { self[string: "mode"] = newValue.rawValue }
    }
    public var logLevel: String {
        get { mapping["log-level"]?.stringValue ?? "info" }
        set { self[string: "log-level"] = newValue }
    }
    public var allowLan: Bool {
        get { mapping["allow-lan"]?.boolValue ?? false }
        set { self[bool: "allow-lan"] = newValue }
    }
    public var ipv6: Bool {
        get { mapping["ipv6"]?.boolValue ?? true }
        set { self[bool: "ipv6"] = newValue }
    }
    public var unifiedDelay: Bool {
        get { mapping["unified-delay"]?.boolValue ?? true }
        set { self[bool: "unified-delay"] = newValue }
    }
    public var secret: String {
        get { mapping["secret"]?.stringValue ?? mapping["secret"]?.intValue.map(String.init) ?? "" }
        set { self[string: "secret"] = newValue }
    }
    public var externalController: String {
        get {
            let raw = mapping["external-controller"]?.stringValue ?? ""
            if raw.isEmpty { return ClashDefaults.controllerAddress }
            return raw.hasPrefix(":") ? "127.0.0.1\(raw)" : raw
        }
        set { self[string: "external-controller"] = newValue }
    }
    /// Parses `host:port`, `:port`, `[ipv6]:port` or an unbracketed `ipv6:port`.
    /// Returns nil for malformed addresses, invalid ports, or host characters that
    /// could confuse URL construction.
    public static func parseControllerAddress(_ raw: String) -> (host: String, port: Int)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("://"), !trimmed.contains("/"), !trimmed.contains("?"), !trimmed.contains("#"), !trimmed.contains("@") else { return nil }
        var host = ""
        var portText = ""
        if trimmed.hasPrefix("[") {
            guard let close = trimmed.firstIndex(of: "]") else { return nil }
            host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close])
            let rest = trimmed[trimmed.index(after: close)...]
            guard rest.hasPrefix(":"), !host.isEmpty else { return nil }
            portText = String(rest.dropFirst())
        } else if trimmed.hasPrefix(":") {
            host = ClashDefaults.controllerHost
            portText = String(trimmed.dropFirst())
        } else {
            guard let colon = trimmed.lastIndex(of: ":") else { return nil }
            host = String(trimmed[..<colon])
            portText = String(trimmed[trimmed.index(after: colon)...])
            if host.isEmpty { host = ClashDefaults.controllerHost }
        }
        guard !portText.isEmpty, portText.allSatisfy(\.isNumber), let port = Int(portText), (1...65535).contains(port) else { return nil }
        guard !host.contains(where: { $0.isWhitespace }) else { return nil }
        return (host, port)
    }

    public static func normalizedControllerAddress(host: String, port: Int) -> String {
        host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }

    public var controllerHost: String {
        let value = mapping["external-controller"]?.stringValue ?? ClashDefaults.controllerAddress
        let host = Self.parseControllerAddress(value)?.host ?? ClashDefaults.controllerHost
        return (host.isEmpty || host == "0.0.0.0" || host == "::" || host == "[::]") ? ClashDefaults.controllerHost : host
    }
    public var controllerPort: Int {
        let value = mapping["external-controller"]?.stringValue ?? ClashDefaults.controllerAddress
        return Self.parseControllerAddress(value)?.port ?? ClashDefaults.controllerPort
    }

    public var tun: [String: YAMLValue] {
        get { mapping["tun"]?.objectValue ?? [:] }
        set { mapping["tun"] = .object(newValue) }
    }

    public var tunEnabled: Bool {
        get { tun["enable"]?.boolValue ?? false }
        set {
            var values = tun
            values["enable"] = .bool(newValue)
            tun = values
        }
    }

    public var tunStack: String {
        get { tun["stack"]?.stringValue ?? "system" }
        set {
            var values = tun
            values["stack"] = .string(newValue)
            tun = values
        }
    }

    public var tunAutoRoute: Bool {
        get { tun["auto-route"]?.boolValue ?? true }
        set {
            var values = tun
            values["auto-route"] = .bool(newValue)
            tun = values
        }
    }

    public var tunStrictRoute: Bool {
        get { tun["strict-route"]?.boolValue ?? false }
        set {
            var values = tun
            values["strict-route"] = .bool(newValue)
            tun = values
        }
    }

    public var tunAutoDetectInterface: Bool {
        get { tun["auto-detect-interface"]?.boolValue ?? true }
        set {
            var values = tun
            values["auto-detect-interface"] = .bool(newValue)
            tun = values
        }
    }

    public var tunMTU: Int {
        get { tun["mtu"]?.intValue ?? 1500 }
        set {
            var values = tun
            values["mtu"] = .int(newValue)
            tun = values
        }
    }

    public var tunDevice: String {
        get { tun["device"]?.stringValue ?? "" }
        set {
            var values = tun
            values["device"] = .string(newValue)
            tun = values
        }
    }

    public var tunDNSHijack: String {
        get {
            let items = tun["dns-hijack"]?.arrayValue?.compactMap(\.stringValue) ?? []
            return items.joined(separator: ",")
        }
        set {
            let items = newValue.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            var values = tun
            values["dns-hijack"] = .array(items.map { .string($0) })
            tun = values
        }
    }

    public func yaml() -> YAMLValue { .object(mapping) }

    public mutating func normalise() {
        if mapping["mixed-port"]?.intValue == nil || mapping["mixed-port"]?.intValue == 0 {
            mapping["mixed-port"] = .int(ClashDefaults.mixedPort)
        }
        let existingSecret = mapping["secret"]?.stringValue ?? mapping["secret"]?.intValue.map(String.init)
        if existingSecret?.isEmpty ?? true {
            mapping["secret"] = .string(Self.randomSecret())
        }
        var values = tun
        let defaults = Self.template().tun
        for (key, value) in defaults where values[key] == nil {
            values[key] = value
        }
        values["enable"] = .bool(values["enable"]?.boolValue ?? false)
        tun = values
        if mapping["mode"] == nil { mapping["mode"] = .string(ClashMode.rule.rawValue) }
        if mapping["allow-lan"] == nil { mapping["allow-lan"] = .bool(false) }
        if mapping["ipv6"] == nil { mapping["ipv6"] = .bool(true) }
        if mapping["unified-delay"] == nil { mapping["unified-delay"] = .bool(true) }
        if mapping["log-level"] == nil { mapping["log-level"] = .string("info") }
        if mapping["external-controller"] == nil { mapping["external-controller"] = .string(ClashDefaults.controllerAddress) }
    }

    private static func validPort(_ value: Int?, fallback: Int) -> Int {
        guard let value, (1...65535).contains(value) else { return fallback }
        return value
    }
}

// MARK: - Profiles

public struct ProfileExtra: Equatable, Sendable {
    /// Keeps `upload + download` and `total - used` comfortably inside `Int` even for
    /// hostile subscription headers or hand-edited `profiles.yaml` files.
    public static let maxUsageValue = 1_000_000_000_000_000_000
    public static let maxExpireValue = 32_503_680_000 // year 3000

    public var upload: Int = 0
    public var download: Int = 0
    public var total: Int = 0
    public var expire: Int = 0

    public init(upload: Int = 0, download: Int = 0, total: Int = 0, expire: Int = 0) {
        self.upload = min(max(0, upload), Self.maxUsageValue)
        self.download = min(max(0, download), Self.maxUsageValue)
        self.total = min(max(0, total), Self.maxUsageValue)
        self.expire = min(max(0, expire), Self.maxExpireValue)
    }

    init(yaml: YAMLValue?) {
        let map = yaml?.objectValue ?? [:]
        self.init(
            upload: map["upload"]?.intValue ?? 0,
            download: map["download"]?.intValue ?? 0,
            total: map["total"]?.intValue ?? 0,
            expire: map["expire"]?.intValue ?? 0
        )
    }

    func yaml() -> YAMLValue {
        .object([
            "upload": .int(upload), "download": .int(download), "total": .int(total), "expire": .int(expire),
        ])
    }
}

public struct ProfileOption: Equatable, Sendable {
    public var userAgent: String?
    public var withProxy: Bool?
    public var selfProxy: Bool?
    public var updateInterval: Int?
    public var timeoutSeconds: Int?
    public var acceptInvalidCerts: Bool?
    public var allowAutoUpdate: Bool?
    public var merge: String?
    public var script: String?
    public var rules: String?
    public var proxies: String?
    public var groups: String?

    public init() {}

    public func companionUID(_ kind: ProfileCompanionKind) -> String? {
        switch kind {
        case .merge: return merge
        case .script: return script
        case .rules: return rules
        case .proxies: return proxies
        case .groups: return groups
        }
    }

    init(yaml: YAMLValue?) {
        guard let map = yaml?.objectValue else { return }
        userAgent = map["user_agent"]?.stringValue
        withProxy = map["with_proxy"]?.boolValue
        selfProxy = map["self_proxy"]?.boolValue
        updateInterval = map["update_interval"]?.intValue.map { min(max(0, $0), ProfileUpdateLimits.maxIntervalMinutes) }
        timeoutSeconds = map["timeout_seconds"]?.intValue
        acceptInvalidCerts = map["danger_accept_invalid_certs"]?.boolValue
        allowAutoUpdate = map["allow_auto_update"]?.boolValue
        merge = map["merge"]?.stringValue
        script = map["script"]?.stringValue
        rules = map["rules"]?.stringValue
        proxies = map["proxies"]?.stringValue
        groups = map["groups"]?.stringValue
    }

    func yaml() -> YAMLValue {
        var map: [String: YAMLValue] = [:]
        if let userAgent { map["user_agent"] = .string(userAgent) }
        if let withProxy { map["with_proxy"] = .bool(withProxy) }
        if let selfProxy { map["self_proxy"] = .bool(selfProxy) }
        if let updateInterval { map["update_interval"] = .int(updateInterval) }
        if let timeoutSeconds { map["timeout_seconds"] = .int(timeoutSeconds) }
        if let acceptInvalidCerts { map["danger_accept_invalid_certs"] = .bool(acceptInvalidCerts) }
        if let allowAutoUpdate { map["allow_auto_update"] = .bool(allowAutoUpdate) }
        if let merge { map["merge"] = .string(merge) }
        if let script { map["script"] = .string(script) }
        if let rules { map["rules"] = .string(rules) }
        if let proxies { map["proxies"] = .string(proxies) }
        if let groups { map["groups"] = .string(groups) }
        return .object(map)
    }
}

public enum ProfileCompanionKind: String, CaseIterable, Sendable {
    case merge, script, rules, proxies, groups
}

public struct ProfileItem: Equatable, Sendable, Identifiable {
    public var uid: String
    public var type: ProfileItemType
    public var name: String
    public var file: String?
    public var desc: String?
    public var url: String?
    public var selected: [String: String]
    public var extra: ProfileExtra?
    public var updated: Int?
    public var option: ProfileOption?
    public var home: String?
    /// Unknown keys from `profiles.yaml` (for example legacy `proxy_chains`).
    public var unknownFields: [String: YAMLValue] = [:]

    public var id: String { uid }

    public init(uid: String, type: ProfileItemType, name: String) {
        self.uid = uid
        self.type = type
        self.name = name
        self.selected = [:]
    }

    init(yaml: YAMLValue) {
        let map = yaml.objectValue ?? [:]
        uid = map["uid"]?.stringValue ?? UUID().uuidString
        type = ProfileItemType(rawValue: (map["type"]?.stringValue ?? "").lowercased()) ?? .local
        name = map["name"]?.stringValue ?? "Profile"
        if let rawFile = map["file"]?.stringValue, ConfigStore.isSafeProfileFileName(rawFile) {
            file = rawFile
        } else {
            file = nil
        }
        desc = map["desc"]?.stringValue
        url = map["url"]?.stringValue
        selected = [:]
        if let selections = map["selected"]?.arrayValue {
            for entry in selections {
                if let group = entry.objectValue?["name"]?.stringValue, let now = entry.objectValue?["now"]?.stringValue {
                    selected[group] = now
                }
            }
        }
        extra = map["extra"] == nil ? nil : ProfileExtra(yaml: map["extra"])
        updated = map["updated"]?.intValue
        option = map["option"] == nil ? nil : ProfileOption(yaml: map["option"])
        home = map["home"]?.stringValue
        let known: Set<String> = ["uid", "type", "name", "file", "desc", "url", "selected", "extra", "updated", "option", "home"]
        unknownFields = map.filter { !known.contains($0.key) }
    }

    func yaml() -> YAMLValue {
        var map: [String: YAMLValue] = unknownFields
        map["uid"] = .string(uid)
        map["type"] = .string(type.rawValue)
        map["name"] = .string(name)
        if let file { map["file"] = .string(file) }
        if let desc { map["desc"] = .string(desc) }
        if let url { map["url"] = .string(url) }
        if !selected.isEmpty {
            map["selected"] = .array(selected.map { .object(["name": .string($0.key), "now": .string($0.value)]) })
        }
        if let extra { map["extra"] = extra.yaml() }
        if let updated { map["updated"] = .int(updated) }
        if let option { map["option"] = option.yaml() }
        if let home { map["home"] = .string(home) }
        return .object(map)
    }

    public var isUserProfile: Bool { type == .remote || type == .local }
}

public struct ProfileIndex: Equatable, Sendable {
    public var current: String?
    public var items: [ProfileItem]
    public var extra: [String: YAMLValue] = [:]

    public init(current: String? = nil, items: [ProfileItem] = []) {
        self.current = current
        self.items = items
    }

    public init(yaml: YAMLValue?) {
        let map = yaml?.objectValue ?? [:]
        current = map["current"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        items = map["items"]?.arrayValue?.map(ProfileItem.init(yaml:)) ?? []
        extra = map.filter { $0.key != "current" && $0.key != "items" }
    }

    public func yaml() -> YAMLValue {
        var map = extra
        if let current { map["current"] = .string(current) }
        map["items"] = .array(items.map { $0.yaml() })
        return .object(map)
    }

    public var userProfiles: [ProfileItem] { items.filter(\.isUserProfile) }
    public var currentProfile: ProfileItem? { items.first { $0.uid == current && $0.isUserProfile } }
    public func item(uid: String) -> ProfileItem? { items.first { $0.uid == uid } }
    public func companion(for profile: ProfileItem, kind: ProfileCompanionKind) -> ProfileItem? {
        guard let companionUID = profile.option?.companionUID(kind) else { return nil }
        return items.first { $0.uid == companionUID }
    }
}

// MARK: - Runtime configuration

public struct RenderedRuntimeConfig: Sendable {
    public let config: YAMLValue
    public let yaml: String
    public let scriptLogs: [String: [ScriptLogEntry]]
    public let discardedKeys: [String]

    public init(config: YAMLValue, yaml: String, scriptLogs: [String: [ScriptLogEntry]] = [:], discardedKeys: [String] = []) {
        self.config = config
        self.yaml = yaml
        self.scriptLogs = scriptLogs
        self.discardedKeys = discardedKeys
    }
}

public struct ScriptLogEntry: Equatable, Sendable {
    public let level: String
    public let message: String
    public init(level: String, message: String) {
        self.level = level
        self.message = message
    }
}

public struct ScriptError: Error, LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public struct AppError: Error, LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public init(_ error: Error) { self.message = error.localizedDescription }
    public var errorDescription: String? { message }
}

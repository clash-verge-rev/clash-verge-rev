import AppKit
import Combine
import Foundation
import SwiftUI
import ClashVergeCore

// MARK: - View-facing value types

struct ProxyViewSnapshot: Equatable {
    var proxies: [String: ProxyNode] = [:]
    var groups: [ProxyNode] = []
    var providers: [ProxyProvider] = []

    static let empty = ProxyViewSnapshot()
}

enum DelayState: Equatable {
    case idle
    case testing
    case success(Int)
    case timeout
    case failed(String)

    var milliseconds: Int? {
        if case .success(let value) = self { return value }
        return nil
    }

    var isTesting: Bool {
        if case .testing = self { return true }
        return false
    }
}

struct TrafficPoint: Identifiable, Equatable {
    let date: Date
    let upload: Int
    let download: Int
    var id: Date { date }
}

enum LogSource: String, CaseIterable, Identifiable {
    case app
    case core
    var id: String { rawValue }
}

struct LogRecord: Identifiable, Equatable {
    let id = UUID()
    let date: Date
    let level: String
    let category: String
    let message: String
    let source: LogSource
}

enum ToastStyle {
    case info, success, warning, error
}

struct ToastMessage: Identifiable, Equatable {
    let id = UUID()
    let style: ToastStyle
    let message: String
}

struct CommandRequest: Equatable {
    enum Kind {
        case importProfile
        case showRuntimeConfig
        case showBackup
    }
    let id = UUID()
    let kind: Kind
}

struct CurrentNodeInfo {
    let group: String
    let node: String
    let delay: Int?
}

enum CoreStatusPresentation: Equatable {
    case stopped, starting, running, stopping, failed
}

// MARK: - App model

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    // Persisted state
    @Published var verge: VergeConfig
    @Published var clash: ClashConfig
    @Published var profiles: ProfileIndex

    // Navigation & core
    @Published var currentPage: AppPage = .home
    @Published var coreState: CoreRunState = .stopped
    @Published var coreVersion: String = ""
    @Published var corePath: String = ""
    @Published var coreStartedAt: Date?
    @Published var isApplyingConfig = false
    @Published var isSwitchingProfile = false
    @Published var isBootstrapped = false

    // Proxies
    @Published var proxySnapshot: ProxyViewSnapshot = .empty
    @Published var proxyDelays: [String: DelayState] = [:]
    @Published var proxyMode: ClashMode = .rule
    @Published var testingGroups: Set<String> = []
    @Published var testingAllProxies = false
    @Published var updatingProviders: Set<String> = []
    @Published var providersPresented = false

    // Rules
    @Published var rules: [RuleItem] = []
    @Published var ruleProviders: [RuleProvider] = []
    @Published var updatingRuleProviders: Set<String> = []
    @Published var ruleProvidersPresented = false

    // Connections & traffic
    @Published var connections: ConnectionsSnapshot = .empty
    @Published var connectionsPaused = false
    @Published var traffic: TrafficSample = .zero
    @Published var trafficHistory: [TrafficPoint] = []
    @Published var memory: MemorySample = .zero

    // Logs
    @Published var appLogs: [LogRecord] = []
    @Published var coreLogs: [LogRecord] = []

    // Test page
    @Published var unlockResults: [String: UnlockResult] = [:]
    @Published var unlockRunning: Set<String> = []

    // Home/system info
    @Published var ipInfo: PublicIPInfo?
    @Published var ipLoading = false
    @Published var systemInfo: SystemInformation = NetworkInfoService.systemInformation()
    @Published var networkInterfaces: [NetworkInterfaceInfo] = []
    @Published var systemProxyStatus: SystemProxyStatus?
    @Published var launchAtLoginEnabled = false
    @Published var primaryNetworkService: String?

    // Updates
    @Published var updateInfo: UpdateInfo?
    @Published var isCheckingUpdate = false
    @Published var lastUpdateCheck: Date?

    // Profiles async state
    @Published var importingProfile = false
    @Published var updatingProfileUIDs: Set<String> = []
    @Published var isUpdatingAllProfiles = false
    @Published var activatingProfileUID: String?

    // Backups
    @Published var localBackups: [BackupRecord] = []
    @Published var webDAVBackups: [BackupRecord] = []
    @Published var backupBusy = false
    @Published var webDAVPassword: String = ""

    // UI feedback
    @Published var toast: ToastMessage?
    @Published var commandRequest: CommandRequest?
    @Published var lastErrorMessage: String?

    // Services
    let paths: AppPaths
    let store: ConfigStore
    let profileService: ProfileService
    let coreManager: CoreManager
    let logger: FileLogger
    let coreLogger: FileLogger
    let systemProxyService: SystemProxyService
    let backupService: BackupService
    let updateService: UpdateService
    let networkInfoService: NetworkInfoService
    let launchAtLoginService: LaunchAtLoginService
    let diagnosticsService: DiagnosticsService
    var vergeLoadFailed: Bool
    var clashLoadFailed: Bool
    var profilesLoadFailed: Bool

    var streamTasks: [Task<Void, Never>] = []
    var activeStream: MihomoStream?
    var pollingTask: Task<Void, Never>?
    var schedulerTask: Task<Void, Never>?
    var bootstrapTask: Task<Void, Never>?
    var applyTask: Task<Bool, Never>?
    var cachedAPI: MihomoAPI?
    var cachedAPISignature = ""
    var cachedUnlockService: MediaUnlockService?
    var cachedUnlockProxySignature = ""
    var lastTrafficDate = Date.distantPast
    var lastMemoryDate = Date.distantPast
    var lastMemoryPoll = Date.distantPast
    var lastTrafficTotals: (up: Int, down: Int, date: Date)?
    var lastCoreWebSocketLog = Date.distantPast
    var coreFailureHandled = false
    var isShuttingDown = false
    var isReloadingAfterRestore = false
    var isApplyingSystemProxy = false

    var hasConfigLoadFailure: Bool { vergeLoadFailed || clashLoadFailed || profilesLoadFailed }

    // MARK: Init

    init(paths: AppPaths = .standard) {
        self.paths = paths
        let store = ConfigStore(paths: paths)
        self.store = store
        let isFreshInstall = !FileManager.default.fileExists(atPath: paths.configFile.path)
        try? store.bootstrap()

        var verge: VergeConfig
        var vergeFailed = false
        do {
            verge = try store.tryLoadVerge()
        } catch {
            verge = VergeConfig()
            verge.language = Localization.systemLanguage
            vergeFailed = true
        }
        if isFreshInstall {
            verge.language = Localization.systemLanguage
            try? store.saveVerge(verge)
        }
        var clash: ClashConfig
        var clashFailed = false
        do {
            clash = try store.tryLoadClash()
        } catch {
            clash = ClashConfig.template()
            clashFailed = true
        }
        var profiles: ProfileIndex
        var profilesFailed = false
        do {
            profiles = try store.tryLoadProfiles()
        } catch {
            profiles = ProfileIndex()
            profilesFailed = true
        }
        self.vergeLoadFailed = vergeFailed
        self.clashLoadFailed = clashFailed
        self.profilesLoadFailed = profilesFailed
        self._verge = Published(initialValue: verge)
        self._clash = Published(initialValue: clash)
        self._profiles = Published(initialValue: profiles)
        self.proxyMode = clash.mode
        self.currentPage = AppPage.page(forPath: verge.startPage)

        self.logger = FileLogger(fileURL: paths.latestLogFile)
        self.coreLogger = FileLogger(fileURL: paths.coreLogFile)
        self.profileService = ProfileService(store: store)
        self.coreManager = CoreManager()
        self.systemProxyService = SystemProxyService()
        self.backupService = BackupService(paths: paths)
        self.updateService = UpdateService()
        self.networkInfoService = NetworkInfoService()
        self.launchAtLoginService = LaunchAtLoginService()
        self.launchAtLoginEnabled = self.launchAtLoginService.isEnabled
        self.diagnosticsService = DiagnosticsService(paths: paths)
        self.webDAVPassword = KeychainStore.readPassword()
        self.localBackups = self.backupService.listLocalBackups()
        self.systemInfo = NetworkInfoService.systemInformation()
        self.networkInterfaces = NetworkInfoService.interfaces()
        self.corePath = paths.locateCore(named: verge.clashCore)?.path ?? ""
        Localization.shared.setLanguage(verge.language)
        AccentColorResolver.apply(hex: verge.themeSetting.primaryColor)

        self.coreManager.onLog = { [weak self] message in
            Task { @MainActor [weak self] in self?.handleCoreStdout(message) }
        }
        self.coreManager.onStateChange = { [weak self] state in
            Task { @MainActor [weak self] in self?.handleCoreManagerState(state) }
        }
    }

    // MARK: Computed helpers

    var currentProfile: ProfileItem? { profiles.currentProfile }

    var isCoreRunning: Bool {
        if case .running = coreState { return true }
        return false
    }

    var isCoreBusy: Bool {
        switch coreState {
        case .starting, .stopping: return true
        default: return false
        }
    }

    var coreStatus: CoreStatusPresentation {
        switch coreState {
        case .stopped: return .stopped
        case .starting: return .starting
        case .running: return .running
        case .stopping: return .stopping
        case .failed: return .failed
        }
    }

    var coreFailureMessage: String? {
        if case .failed(let message) = coreState { return message }
        return nil
    }

    var canStartCore: Bool {
        currentProfile != nil && !isCoreRunning && !isCoreBusy
    }

    var mixedPort: Int { clash.mixedPort }

    var systemProxyBypassList: [String] {
        SystemProxyService.bypassList(useDefault: verge.useDefaultBypass, custom: verge.systemProxyBypass)
    }

    var activeDNSOverride: Bool {
        verge.dnsOverrideEnabled(for: currentProfile?.uid)
    }

    var uptime: TimeInterval? {
        guard let coreStartedAt, isCoreRunning else { return nil }
        return max(0, Date().timeIntervalSince(coreStartedAt))
    }

    var currentNode: CurrentNodeInfo? {
        guard !proxySnapshot.groups.isEmpty else { return nil }
        let candidates: [ProxyNode]
        if proxyMode == .global, let global = proxySnapshot.groups.first(where: { $0.name == "GLOBAL" }) {
            candidates = [global]
        } else {
            candidates = proxySnapshot.groups.filter { $0.name != "GLOBAL" } + proxySnapshot.groups.filter { $0.name == "GLOBAL" }
        }
        for group in candidates {
            guard let now = group.now, !now.isEmpty else { continue }
            let builtin = ["DIRECT", "REJECT", "REJECT-DROP", "PASS", "COMPATIBLE"].contains(now)
            let delay = builtin ? nil : (proxySnapshot.proxies[now]?.latestDelay ?? proxyDelays[now]?.milliseconds)
            return CurrentNodeInfo(group: group.name, node: now, delay: delay)
        }
        return nil
    }

    var proxyCount: Int {
        proxySnapshot.proxies.values.filter { $0.all == nil && !["DIRECT", "REJECT", "REJECT-DROP", "PASS", "COMPATIBLE"].contains($0.name) }.count
    }

    var locale: Localization { Localization.shared }

    func selectPage(_ page: AppPage) {
        currentPage = page
    }

    func request(_ kind: CommandRequest.Kind) {
        switch kind {
        case .importProfile, .showRuntimeConfig: currentPage = .profiles
        case .showBackup: currentPage = .settings
        }
        commandRequest = CommandRequest(kind: kind)
    }

    // MARK: Bootstrap

    func bootstrapInBackground() {
        guard !isBootstrapped, bootstrapTask == nil else { return }
        bootstrapTask = Task { @MainActor [weak self] in
            await self?.bootstrap()
        }
    }

    func bootstrap() async {
        guard !isBootstrapped else { return }
        isBootstrapped = true
        Localization.shared.setLanguage(verge.language)
        appendLog(level: "info", category: "App", message: "Clash Verge \(ClashDefaults.appVersion) started")
        refreshSystemInfo()
        Task { await refreshSystemProxyStatus() }

        if hasConfigLoadFailure {
            let names = [vergeLoadFailed ? "verge.yaml" : nil, clashLoadFailed ? "config.yaml" : nil, profilesLoadFailed ? "profiles.yaml" : nil].compactMap { $0 }.joined(separator: ", ")
            let message = "Configuration could not be parsed (\(names)). The original files were left untouched; fix or restore them and restart Clash Verge."
            appendLog(level: "error", category: "Config", message: message)
            coreState = .failed(message)
            // Still restore direct networking if macOS points at our dead proxy port.
            await disableStaleSystemProxyIfNeeded()
            return
        }

        if currentProfile != nil, paths.locateCore(named: verge.clashCore) != nil {
            let started = await startCore(showErrors: false)
            if !started, verge.enableTunMode {
                // A persisted TUN preference must not strand the next launch: fall back to a normal start.
                verge.enableTunMode = false
                clash.tunEnabled = false
                try? store.saveVerge(verge)
                try? store.saveClash(clash)
                if await startCore(showErrors: false) {
                    showToast(Localization.shared.t("settings.sections.system.notifications.tunMode.autoDisabled"), style: .warning, duration: 4)
                }
            }
        } else if currentProfile == nil {
            coreState = .stopped
        } else {
            coreState = .failed("Mihomo core not found. Install it with Homebrew or choose a core binary in Settings.")
            corePath = ""
        }
        if !isCoreRunning {
            await disableStaleSystemProxyIfNeeded()
        }
        startBackgroundScheduler()
        if verge.autoCheckUpdate {
            Task {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                if !Task.isCancelled { await checkForUpdates(silent: true) }
            }
        }
    }

    func refreshSystemInfo() {
        systemInfo = NetworkInfoService.systemInformation()
        networkInterfaces = NetworkInfoService.interfaces()
        if let located = paths.locateCore(named: verge.clashCore) {
            corePath = located.path
        } else if !isCoreRunning {
            corePath = ""
        }
        launchAtLoginEnabled = launchAtLoginService.isEnabled
    }

    // MARK: Logging & toast

    func appendLog(level: String, category: String, message: String) {
        let record = LogRecord(date: Date(), level: level, category: category, message: message, source: .app)
        appLogs.append(record)
        if appLogs.count > 2500 { appLogs.removeFirst(appLogs.count - 2500) }
        logger.log(level: level, category: category, message: message)
    }

    func appendCoreLog(level: String, message: String, fromWebSocket: Bool) {
        let date = Date()
        if fromWebSocket {
            lastCoreWebSocketLog = date
        } else if date.timeIntervalSince(lastCoreWebSocketLog) < 4 {
            // Structured WebSocket logs are already shown; keep the raw stdout copy in the file only.
            return
        }
        let record = LogRecord(date: date, level: level, category: "Core", message: message, source: .core)
        coreLogs.append(record)
        if coreLogs.count > 2500 { coreLogs.removeFirst(coreLogs.count - 2500) }
    }

    func clearLogs(source: LogSource) {
        switch source {
        case .app: appLogs.removeAll()
        case .core: coreLogs.removeAll()
        }
    }

    /// Blocks every persistence entry point while configuration failed to load or a
    /// backup restore is replacing files, so the on-disk originals are never clobbered.
    @discardableResult
    func rejectIfConfigLoadFailed() -> Bool {
        if isReloadingAfterRestore { return true }
        guard hasConfigLoadFailure else { return false }
        showToast(Localization.shared.t("native.core.configLoadFailed"), style: .warning, duration: 4.5)
        return true
    }

    func showToast(_ message: String, style: ToastStyle = .info, duration: TimeInterval = 2.8) {
        let item = ToastMessage(style: style, message: message)
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { toast = item }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard let self else { return }
            if self.toast?.id == item.id {
                withAnimation(.easeOut(duration: 0.2)) { self.toast = nil }
            }
        }
    }

    func showError(_ error: Error, prefix: String? = nil) {
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        if let prefix { appendLog(level: "error", category: "App", message: "\(prefix): \(message)") }
        let full = prefix.map { "\($0): \(message)" } ?? message
        lastErrorMessage = full
        showToast(full, style: .error, duration: 4.5)
    }

    func showError(_ message: String) {
        appendLog(level: "error", category: "App", message: message)
        lastErrorMessage = message
        showToast(message, style: .error, duration: 4.5)
    }

    // MARK: Generic config mutations

    func setVerge<Value>(_ keyPath: WritableKeyPath<VergeConfig, Value>, _ value: Value, restart: Bool = false, toast: String? = nil) {
        var copy = verge
        copy[keyPath: keyPath] = value
        Task { await commitVerge(copy, restart: restart, toast: toast) }
    }

    @discardableResult
    func commitVerge(_ newValue: VergeConfig, restart: Bool = false, toast: String? = nil) async -> Bool {
        if rejectIfConfigLoadFailed() { return false }
        let previous = verge
        verge = newValue
        do {
            try store.saveVerge(newValue)
        } catch {
            showError(error)
            verge = previous
            return false
        }
        applyVergeSideEffects(from: previous, to: newValue)
        if restart {
            _ = await applyConfiguration()
        }
        if let toast { showToast(toast, style: .success) }
        return true
    }

    private func applyVergeSideEffects(from previous: VergeConfig, to newValue: VergeConfig) {
        if previous.language != newValue.language {
            Localization.shared.setLanguage(newValue.language)
        }
        if previous.clashCore != newValue.clashCore {
            refreshSystemInfo()
        }
        if previous.themeSetting.primaryColor != newValue.themeSetting.primaryColor {
            AccentColorResolver.apply(hex: newValue.themeSetting.primaryColor)
        }
    }

    func saveClash() async {
        if rejectIfConfigLoadFailed() { return }
        do {
            try store.saveClash(clash)
        } catch {
            showError(error)
        }
    }

    func setCurrentPageFromConfig() {
        currentPage = AppPage.page(forPath: verge.startPage)
    }

    // MARK: Background scheduler

    private func startBackgroundScheduler() {
        schedulerTask?.cancel()
        schedulerTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                guard !Task.isCancelled, let self else { break }
                tick += 1
                await self.runScheduledProfileUpdates()
                await self.runScheduledBackupIfNeeded()
                if tick % 20 == 0 { await self.refreshSystemProxyStatus() }
            }
        }
    }
}

import AppKit
import Foundation
import ClashVergeCore

extension AppModel {
    // MARK: IP information

    func refreshPublicIP() async {
        guard !ipLoading else { return }
        ipLoading = true
        defer { ipLoading = false }
        ipInfo = await networkInfoService.fetchPublicIP()
    }

    // MARK: Unlock tests

    private func unlockService() -> MediaUnlockService {
        let proxy: (host: String, port: Int)? = isCoreRunning ? ("127.0.0.1", clash.mixedPort) : nil
        let signature = proxy.map { "\($0.host):\($0.port)" } ?? "direct"
        if signature == cachedUnlockProxySignature, let cachedUnlockService { return cachedUnlockService }
        let service = MediaUnlockService(localProxy: proxy)
        cachedUnlockService = service
        cachedUnlockProxySignature = signature
        return service
    }

    func testUnlock(providerID: String) async {
        guard !unlockRunning.contains(providerID) else { return }
        unlockRunning.insert(providerID)
        defer { unlockRunning.remove(providerID) }
        let service = unlockService()
        if MediaUnlockService.builtInProviders.contains(where: { $0.id == providerID }) {
            let result = await service.test(providerID: providerID)
            unlockResults[providerID] = result
        } else if let custom = verge.testList.first(where: { $0.uid == providerID }) {
            let raw = await service.testCustom(urlString: custom.url)
            unlockResults[providerID] = UnlockResult(providerID: providerID, status: raw.status, detail: raw.detail, testedAt: raw.testedAt)
        }
    }

    func testAllUnlock() async {
        let ids = MediaUnlockService.builtInProviders.map(\.id) + verge.testList.map(\.uid)
        var index = 0
        while index < ids.count {
            let batch = Array(ids[index..<min(index + 4, ids.count)])
            await withTaskGroup(of: Void.self) { group in
                for id in batch {
                    group.addTask { @MainActor [weak self] in
                        await self?.testUnlock(providerID: id)
                    }
                }
                await group.waitForAll()
            }
            index += 4
        }
    }

    func saveCustomTest(_ item: UnlockTestItem) async {
        var copy = verge
        if let index = copy.testList.firstIndex(where: { $0.uid == item.uid }) {
            copy.testList[index] = item
        } else {
            copy.testList.append(item)
        }
        unlockResults.removeValue(forKey: item.uid)
        await commitVerge(copy, toast: Localization.shared.t("shared.feedback.notifications.common.saveSuccess"))
    }

    func deleteCustomTest(uid: String) async {
        var copy = verge
        copy.testList.removeAll { $0.uid == uid }
        unlockResults.removeValue(forKey: uid)
        await commitVerge(copy)
    }

    // MARK: Updates

    func checkForUpdates(silent: Bool = false) async {
        guard !isCheckingUpdate else { return }
        isCheckingUpdate = true
        defer { isCheckingUpdate = false }
        lastUpdateCheck = Date()
        do {
            let info = try await updateService.checkForUpdate(currentVersion: ClashDefaults.appVersion)
            updateInfo = info
            if let info {
                showToast(Localization.shared.t("native.settings.verge.updateAvailable", ["version": info.version]), style: .info, duration: 4.5)
            } else if !silent {
                showToast(Localization.shared.t("native.settings.verge.latestVersion"), style: .success)
            }
        } catch {
            if !silent { showError(error) }
        }
    }

    func openReleasePage() {
        if let url = updateInfo?.htmlURL {
            NSWorkspace.shared.open(url)
        } else if let fallback = URL(string: "https://github.com/clash-verge-rev/clash-verge-rev/releases") {
            NSWorkspace.shared.open(fallback)
        }
    }

    // MARK: Auto launch

    func setAutoLaunch(_ enabled: Bool) async {
        if rejectIfConfigLoadFailed() { return }
        do {
            try launchAtLoginService.setEnabled(enabled)
            launchAtLoginEnabled = launchAtLoginService.isEnabled
            var copy = verge
            copy.enableAutoLaunch = enabled
            verge = copy
            try store.saveVerge(copy)
            showToast(Localization.shared.t("shared.feedback.notifications.common.saveSuccess"), style: .success, duration: 1.6)
        } catch {
            launchAtLoginEnabled = launchAtLoginService.isEnabled
            showError(error)
        }
    }

    // MARK: Settings mutations that need a core restart

    func saveDNSOverride(enabled: Bool, content: String) async -> Bool {
        if rejectIfConfigLoadFailed() { return false }
        guard let uid = currentProfile?.uid else {
            showToast(Localization.shared.t("native.core.noProfile"), style: .warning)
            return false
        }
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if enabled && trimmed.isEmpty {
            showError(Localization.shared.t("settings.modals.dns.errors.invalid"))
            return false
        }
        if !trimmed.isEmpty {
            guard let parsed = try? YAMLValue.parse(content), parsed.objectValue != nil else {
                showError(Localization.shared.t("settings.modals.dns.errors.invalidYaml"))
                return false
            }
        }
        let previousVerge = verge
        let previousDNS = store.loadDNSConfig()
        do {
            try store.saveDNSConfig(content)
            var copy = verge
            copy.setDNSOverride(enabled: enabled, profileUID: uid)
            verge = copy
            try store.saveVerge(copy)
        } catch {
            showError(error)
            verge = previousVerge
            try? store.saveDNSConfig(previousDNS)
            try? store.saveVerge(previousVerge)
            return false
        }
        let ok = await applyConfiguration()
        if isReloadingAfterRestore { return false }
        if !ok {
            verge = previousVerge
            try? store.saveVerge(previousVerge)
            try? store.saveDNSConfig(previousDNS)
            _ = await applyConfiguration()
            return false
        }
        return true
    }

    func applyPortSettings(mixed: Int, socks: Int, http: Int, redir: Int, socksEnabled: Bool, httpEnabled: Bool, redirEnabled: Bool) async -> Bool {
        if rejectIfConfigLoadFailed() { return false }
        let ports = [("mixed", mixed, true), ("socks", socks, socksEnabled), ("http", http, httpEnabled), ("redir", redir, redirEnabled)]
        for (_, port, enabled) in ports where enabled {
            guard (1...65535).contains(port) else {
                showError(Localization.shared.t("settings.modals.clashPort.messages.invalidPort"))
                return false
            }
        }
        let enabledPorts = ports.filter { $0.2 }.map(\.1)
        if Set(enabledPorts).count != enabledPorts.count {
            showError(Localization.shared.t("settings.modals.clashPort.messages.duplicatePort"))
            return false
        }
        let previousVerge = verge
        let previousClash = clash
        var nextVerge = verge
        var nextClash = clash
        nextVerge.vergeMixedPort = mixed
        nextVerge.vergeSocksPort = socks
        nextVerge.vergeSocksEnabled = socksEnabled
        nextVerge.vergePort = http
        nextVerge.vergeHttpEnabled = httpEnabled
        nextVerge.vergeRedirPort = redir
        nextVerge.vergeRedirEnabled = redirEnabled
        nextClash.mixedPort = mixed
        nextClash.socksPort = socks
        nextClash.httpPort = http
        nextClash.redirPort = redir
        verge = nextVerge
        clash = nextClash
        do {
            try store.saveVerge(nextVerge)
            try store.saveClash(nextClash)
        } catch {
            showError(error)
            verge = previousVerge
            clash = previousClash
            return false
        }
        if currentProfile != nil && isCoreRunning {
            let ok = await applyConfiguration()
            if isReloadingAfterRestore { return false }
            if !ok {
                verge = previousVerge
                clash = previousClash
                try? store.saveVerge(previousVerge)
                try? store.saveClash(previousClash)
                _ = await applyConfiguration()
                return false
            }
        }
        showToast(Localization.shared.t("settings.modals.clashPort.messages.saved"), style: .success)
        return true
    }

    func applyTunSettings(stack: String, autoRoute: Bool, strictRoute: Bool, autoDetect: Bool, dnsHijack: String, mtu: Int, device: String) async -> Bool {
        if rejectIfConfigLoadFailed() { return false }
        let previousClash = clash
        var next = clash
        next.tunStack = stack
        next.tunAutoRoute = autoRoute
        next.tunStrictRoute = strictRoute
        next.tunAutoDetectInterface = autoDetect
        next.tunDNSHijack = dnsHijack
        next.tunMTU = max(576, min(65535, mtu))
        next.tunDevice = device.trimmingCharacters(in: .whitespacesAndNewlines)
        clash = next
        do { try store.saveClash(next) } catch {
            showError(error)
            clash = previousClash
            return false
        }
        if isCoreRunning {
            let ok = await applyConfiguration()
            if isReloadingAfterRestore { return false }
            if !ok {
                clash = previousClash
                try? store.saveClash(previousClash)
                _ = await applyConfiguration()
                return false
            }
        }
        showToast(Localization.shared.t("settings.modals.tun.messages.applied"), style: .success)
        return true
    }

    func applyExternalController(enabled: Bool, address: String, secret: String) async -> Bool {
        if rejectIfConfigLoadFailed() { return false }
        let trimmedAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = ClashConfig.parseControllerAddress(trimmedAddress) else {
            showError(Localization.shared.t("settings.sections.externalController.messages.addressRequired"))
            return false
        }
        let trimmedSecret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        if enabled && trimmedSecret.isEmpty {
            showError(Localization.shared.t("settings.sections.externalController.messages.secretRequired"))
            return false
        }
        let previousVerge = verge
        let previousClash = clash
        var nextVerge = verge
        var nextClash = clash
        nextVerge.enableExternalController = enabled
        nextClash[string: "external-controller"] = ClashConfig.normalizedControllerAddress(host: parsed.host, port: parsed.port)
        nextClash.secret = trimmedSecret.isEmpty ? ClashConfig.template().secret : trimmedSecret
        verge = nextVerge
        clash = nextClash
        do {
            try store.saveVerge(nextVerge)
            try store.saveClash(nextClash)
        } catch {
            showError(error)
            verge = previousVerge
            clash = previousClash
            return false
        }
        if currentProfile != nil && isCoreRunning {
            let ok = await applyConfiguration()
            if isReloadingAfterRestore { return false }
            if !ok {
                verge = previousVerge
                clash = previousClash
                try? store.saveVerge(previousVerge)
                try? store.saveClash(previousClash)
                _ = await applyConfiguration()
                return false
            }
        }
        return true
    }

    func applyTunnels(yamlText: String) async -> Bool {
        if rejectIfConfigLoadFailed() { return false }
        let trimmed = yamlText.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed: YAMLValue?
        if trimmed.isEmpty {
            parsed = nil
        } else {
            do {
                parsed = try YAMLValue.parse(yamlText)
            } catch {
                showError(error)
                return false
            }
            if parsed?.arrayValue == nil {
                showError(Localization.shared.t("shared.feedback.validation.yaml.mappingError"))
                return false
            }
        }
        let previousClash = clash
        var next = clash
        if let parsed {
            next.mapping["tunnels"] = parsed
        } else {
            next.mapping.removeValue(forKey: "tunnels")
        }
        clash = next
        do { try store.saveClash(next) } catch {
            showError(error)
            clash = previousClash
            return false
        }
        if isCoreRunning {
            let ok = await applyConfiguration()
            if isReloadingAfterRestore { return false }
            if !ok {
                clash = previousClash
                try? store.saveClash(previousClash)
                _ = await applyConfiguration()
                return false
            }
        }
        showToast(Localization.shared.t("shared.feedback.notifications.common.saveSuccess"), style: .success)
        return true
    }

    @discardableResult
    func saveWebUIList(_ urls: [String]) async -> Bool {
        var copy = verge
        copy.webUIList = urls.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return await commitVerge(copy, toast: Localization.shared.t("shared.feedback.notifications.common.saveSuccess"))
    }

    func webUIURL(template: String) -> URL? {
        let encodedSecret = clash.secret.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? clash.secret
        let replaced = template
            .replacingOccurrences(of: "%host", with: effectiveControllerHost)
            .replacingOccurrences(of: "%port", with: String(clash.controllerPort))
            .replacingOccurrences(of: "%secret", with: encodedSecret)
        guard let url = URL(string: replaced), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return nil }
        return url
    }

    // MARK: Backups

    func refreshLocalBackups() {
        localBackups = backupService.listLocalBackups()
    }

    func createLocalBackup(showToast: Bool = true) async {
        guard !backupBusy, !isShuttingDown else { return }
        backupBusy = true
        defer { backupBusy = false }
        do {
            let paths = self.paths
            let record = try await Task.detached(priority: .utility) {
                try BackupService(paths: paths).createLocalBackup()
            }.value
            localBackups = backupService.listLocalBackups()
            appendLog(level: "info", category: "Backup", message: "Backup created: \(record.filename)")
            if showToast { self.showToast(Localization.shared.t("native.settings.verge.backupCreated"), style: .success) }
        } catch {
            showError(error)
        }
    }

    func deleteLocalBackup(named: String) async {
        do {
            let paths = self.paths
            try await Task.detached(priority: .utility) {
                try BackupService(paths: paths).deleteLocalBackup(named: named)
            }.value
            localBackups = backupService.listLocalBackups()
        } catch {
            showError(error)
        }
    }

    func restoreLocalBackup(named: String) async {
        guard !backupBusy, !isShuttingDown else { return }
        backupBusy = true
        defer { backupBusy = false }
        let paths = self.paths
        let ok = await reloadAfterRestore {
            try await Task.detached(priority: .utility) {
                try BackupService(paths: paths).restoreLocalBackup(named: named)
            }.value
        }
        if ok {
            showToast(Localization.shared.t("native.settings.verge.backupRestored"), style: .success, duration: 3.5)
        }
    }

    func importLocalBackup(from url: URL) async {
        do {
            let paths = self.paths
            let record = try await Task.detached(priority: .utility) {
                try BackupService(paths: paths).importLocalBackup(from: url)
            }.value
            localBackups = backupService.listLocalBackups()
            showToast(record.filename, style: .success, duration: 2)
        } catch {
            showError(error)
        }
    }

    func exportLocalBackup(named: String, to url: URL) {
        Task {
            do {
                let paths = self.paths
                try await Task.detached(priority: .utility) {
                    try BackupService(paths: paths).exportLocalBackup(named: named, to: url)
                }.value
                showToast(Localization.shared.t("shared.feedback.notifications.common.saveSuccess"), style: .success)
            } catch {
                showError(error)
            }
        }
    }

    private func webDAVConfig() -> WebDAVConfig? {
        let url = verge.webdavURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else {
            showToast(Localization.shared.t("settings.modals.backup.messages.webdavUrlRequired"), style: .warning)
            return nil
        }
        guard BackupService.normalizedWebDAVBase(url) != nil else {
            showToast(Localization.shared.t("settings.modals.backup.messages.invalidWebdavUrl"), style: .warning)
            return nil
        }
        return WebDAVConfig(url: url, username: verge.webdavUsername, password: webDAVPassword)
    }

    @discardableResult
    func saveWebDAVConfig(url: String, username: String, password: String) async -> Bool {
        if rejectIfConfigLoadFailed() { return false }
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard BackupService.normalizedWebDAVBase(trimmedURL) != nil else {
            let message = Localization.shared.t("settings.modals.backup.messages.invalidWebdavUrl")
            lastErrorMessage = message
            showToast(message, style: .error)
            return false
        }
        let stored = KeychainStore.savePassword(password)
        if !password.isEmpty && !stored {
            let message = Localization.shared.t("native.settings.verge.keychainFailed")
            lastErrorMessage = message
            showToast(message, style: .error, duration: 4)
            return false
        }
        webDAVPassword = password
        var copy = verge
        copy.webdavURL = trimmedURL
        copy.webdavUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let saved = await commitVerge(copy, toast: Localization.shared.t("settings.modals.backup.messages.webdavConfigSaved"))
        if saved {
            webDAVBackups = []
            await refreshWebDAVBackups()
        }
        return saved
    }

    func refreshWebDAVBackups() async {
        guard let config = webDAVConfig() else { return }
        do {
            webDAVBackups = try await backupService.listWebDAV(config: config)
        } catch {
            showError(error)
        }
    }

    func uploadWebDAVBackup() async {
        guard !backupBusy, let config = webDAVConfig() else { return }
        backupBusy = true
        defer { backupBusy = false }
        do {
            _ = try await backupService.uploadWebDAV(config: config)
            webDAVBackups = try await backupService.listWebDAV(config: config)
            localBackups = backupService.listLocalBackups()
            showToast(Localization.shared.t("native.settings.verge.webdavUploaded"), style: .success)
        } catch {
            showError(error)
        }
    }

    func deleteWebDAVBackup(named: String) async {
        guard let config = webDAVConfig() else { return }
        do {
            try await backupService.deleteWebDAV(config: config, named: named)
            webDAVBackups = try await backupService.listWebDAV(config: config)
        } catch {
            showError(error)
        }
    }

    func restoreWebDAVBackup(named: String) async {
        guard !backupBusy, !isShuttingDown, let config = webDAVConfig() else { return }
        backupBusy = true
        defer { backupBusy = false }
        do {
            let url = try await backupService.downloadWebDAV(config: config, named: named)
            let paths = self.paths
            let ok = await reloadAfterRestore {
                try await Task.detached(priority: .utility) {
                    let service = BackupService(paths: paths)
                    let imported = try service.importLocalBackup(from: url)
                    try service.restoreLocalBackup(named: imported.filename)
                }.value
            }
            if ok {
                showToast(Localization.shared.t("native.settings.verge.backupRestored"), style: .success, duration: 3.5)
            }
        } catch {
            showError(error)
        }
    }

    /// Replaces files and reloads all configuration under the lifecycle gate.
    ///
    /// The optional `fileReplacement` closure runs after the old core/proxy are stopped and
    /// before anything is loaded, so no in-flight apply or profile update can overwrite the
    /// restored files.
    @discardableResult
    func reloadAfterRestore(_ fileReplacement: (@Sendable () async throws -> Void)? = nil) async -> Bool {
        // Serialize with any in-flight apply/start; never tear down while it is mutating state.
        while let existing = applyTask {
            _ = await existing.value
        }
        if isShuttingDown { return false }
        isReloadingAfterRestore = true
        // Actor barrier + write lock: synchronous profile operations finish first, and
        // operations suspended at awaits abort when they resume and see restoreMode.
        await profileService.enterRestoreMode()

        // Let in-flight profile imports/updates and proxy changes finish before replacing
        // files; new ones are rejected while isReloadingAfterRestore is set.
        while importingProfile || !updatingProfileUIDs.isEmpty || isUpdatingAllProfiles || isApplyingSystemProxy {
            if isShuttingDown {
                await profileService.exitRestoreMode()
                isReloadingAfterRestore = false
                return false
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }

        // Tear down the old runtime first, including any OS proxy pointing at the old port.
        // Call the service directly (not applySystemProxy) so the old in-memory verge.yaml is
        // not written over the configuration files that are being restored.
        let proxyStatus = await systemProxyService.status()
        if verge.enableSystemProxy || (proxyStatus.enabled && proxyStatus.port == clash.mixedPort) {
            let host = verge.proxyHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "127.0.0.1" : verge.proxyHost
            _ = try? await systemProxyService.setEnabled(false, host: host, port: clash.mixedPort, bypass: systemProxyBypassList)
        }
        stopStreams()
        pollingTask?.cancel()
        pollingTask = nil
        cachedAPI?.invalidate()
        cachedAPI = nil
        cachedAPISignature = ""
        cachedUnlockService = nil
        cachedUnlockProxySignature = ""
        coreState = .stopping
        await coreManager.stop()
        coreState = .stopped
        coreStartedAt = nil
        resetRuntimeState()

        if let fileReplacement {
            do {
                try await fileReplacement()
            } catch {
                await profileService.exitRestoreMode()
                isReloadingAfterRestore = false
                let message = "Backup restore failed: \(error.localizedDescription)"
                appendLog(level: "error", category: "Backup", message: message)
                coreState = .failed(message)
                showError(error)
                return false
            }
        }

        let liveWebDAV = (verge.webdavURL, verge.webdavUsername)
        var shouldApply = false
        do {
            var loadedVerge = try store.tryLoadVerge()
            let loadedClash = try store.tryLoadClash()
            _ = try store.tryLoadProfiles()
            // Backups contain connection settings, not credentials: keep the live WebDAV
            // endpoint so the Keychain password is never sent to a host from a backup.
            if loadedVerge.webdavURL != liveWebDAV.0 || loadedVerge.webdavUsername != liveWebDAV.1 {
                loadedVerge.webdavURL = liveWebDAV.0
                loadedVerge.webdavUsername = liveWebDAV.1
                try? store.saveVerge(loadedVerge)
            }
            verge = loadedVerge
            clash = loadedClash
            profiles = await profileService.reload()
            vergeLoadFailed = false
            clashLoadFailed = false
            profilesLoadFailed = false
            proxyMode = clash.mode
            Localization.shared.setLanguage(verge.language)
            AccentColorResolver.apply(hex: verge.themeSetting.primaryColor)
            launchAtLoginEnabled = launchAtLoginService.isEnabled
            webDAVBackups = []
            localBackups = backupService.listLocalBackups()
            refreshSystemInfo()
            await refreshSystemProxyStatus()
            shouldApply = currentProfile != nil
        } catch {
            await profileService.exitRestoreMode()
            isReloadingAfterRestore = false
            let message = "Restored configuration could not be loaded: \(error.localizedDescription)"
            appendLog(level: "error", category: "Backup", message: message)
            coreState = .failed(message)
            showError(AppError(message))
            return false
        }
        await profileService.exitRestoreMode()
        isReloadingAfterRestore = false
        if shouldApply {
            return await applyConfiguration()
        }
        coreState = .stopped
        return true
    }

    // MARK: Diagnostics

    func diagnosticsReport() -> String {
        let state: String
        switch coreState {
        case .stopped: state = "stopped"
        case .starting: state = "starting"
        case .running: state = "running"
        case .stopping: state = "stopping"
        case .failed(let message): state = "failed: \(message)"
        }
        return diagnosticsService.makeReport(
            coreVersion: coreVersion.isEmpty ? nil : coreVersion,
            corePath: corePath.isEmpty ? nil : corePath,
            coreState: state,
            profileCount: profiles.userProfiles.count,
            runningMode: "Sidecar"
        )
    }

    func copyDiagnostics() {
        let report = diagnosticsReport()
        copyToClipboard(report, toast: Localization.shared.t("native.settings.verge.diagnosticsCopied"))
    }

    func exportDiagnostics() {
        let report = diagnosticsReport()
        let paths = self.paths
        Task {
            do {
                let url = try await Task.detached(priority: .utility) {
                    try DiagnosticsService(paths: paths).exportReport(report)
                }.value
                appendLog(level: "info", category: "App", message: "Diagnostics exported to \(url.path)")
                showToast(Localization.shared.t("native.settings.verge.diagnosticsExported"), style: .success)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                showError(error)
            }
        }
    }
}

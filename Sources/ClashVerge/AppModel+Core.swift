import AppKit
import Foundation
import ClashVergeCore

extension AppModel {
    // MARK: API helpers

    var effectiveControllerHost: String {
        verge.enableExternalController ? clash.controllerHost : ClashDefaults.controllerHost
    }

    var api: MihomoAPI {
        let host = effectiveControllerHost
        let port = clash.controllerPort
        let signature = "\(host):\(port):\(clash.secret)"
        if signature == cachedAPISignature, let cachedAPI { return cachedAPI }
        cachedAPI?.invalidate()
        let client = MihomoAPI(host: host, port: port, secret: clash.secret)
        cachedAPI = client
        cachedAPISignature = signature
        return client
    }

    // MARK: Runtime configuration rendering

    func renderRuntimeConfig() async throws -> RenderedRuntimeConfig {
        var snapshot = await profileService.snapshot()
        guard let current = snapshot.currentProfile else {
            throw AppError(Localization.shared.t("native.core.noProfile"))
        }
        var profile = try await profileService.ensureCompanions(for: current.uid)
        snapshot = await profileService.snapshot()
        if let refreshed = snapshot.item(uid: current.uid) { profile = refreshed }

        let baseText = try await profileService.readFile(uid: profile.uid)

        func rawForCompanion(_ item: ProfileItem?) async -> String {
            guard let item else { return "" }
            return (try? await profileService.rawFile(uid: item.uid)) ?? ""
        }

        var globalMergeItem = snapshot.item(uid: "Merge")
        if globalMergeItem == nil { globalMergeItem = try? await profileService.globalCompanion(.merge) }
        var globalScriptItem = snapshot.item(uid: "Script")
        if globalScriptItem == nil { globalScriptItem = try? await profileService.globalCompanion(.script) }
        let mergeItem = snapshot.companion(for: profile, kind: .merge)
        let scriptItem = snapshot.companion(for: profile, kind: .script)
        let rulesItem = snapshot.companion(for: profile, kind: .rules)
        let proxiesItem = snapshot.companion(for: profile, kind: .proxies)
        let groupsItem = snapshot.companion(for: profile, kind: .groups)

        let globalMergeText = await rawForCompanion(globalMergeItem)
        let globalScript = await rawForCompanion(globalScriptItem)
        let profileMergeText = await rawForCompanion(mergeItem)
        let profileScript = await rawForCompanion(scriptItem)
        let rulesText = await rawForCompanion(rulesItem)
        let proxiesText = await rawForCompanion(proxiesItem)
        let groupsText = await rawForCompanion(groupsItem)

        let dnsEnabled = verge.dnsOverrideEnabled(for: profile.uid)
        let dnsText = dnsEnabled ? store.loadDNSConfig() : nil

        let job = RuntimeRenderJob(
            baseText: baseText,
            profileName: profile.name,
            profileUID: profile.uid,
            globalMergeText: globalMergeText,
            globalScript: globalScript,
            profileMergeText: profileMergeText,
            profileScript: profileScript,
            rulesText: rulesText,
            proxiesText: proxiesText,
            groupsText: groupsText,
            clash: clash,
            verge: verge,
            dnsText: dnsText,
            dnsOverrideEnabled: dnsEnabled
        )
        let paths = self.paths
        // YAML parsing, merge/script execution (JavaScriptCore) and serialization can be
        // expensive for large subscriptions; keep them off the main actor.
        let rendered = try await Task.detached(priority: .userInitiated) {
            let result = try RuntimeRenderJob.render(job)
            try ConfigStore(paths: paths).writeRuntimeConfig(result.yaml)
            return result
        }.value
        profiles = await profileService.snapshot()

        for (uid, entries) in rendered.scriptLogs {
            for entry in entries {
                appendLog(level: entry.level, category: "Script", message: "[\(uid)] \(entry.message)")
            }
        }
        if !rendered.discardedKeys.isEmpty {
            appendLog(level: "warning", category: "Config", message: "Settings-managed keys were kept: \(rendered.discardedKeys.joined(separator: ", "))")
        }
        return rendered
    }

    // MARK: Core lifecycle

    @discardableResult
    func startCore(showErrors: Bool = true) async -> Bool {
        if isCoreRunning { return true }
        if let existing = applyTask {
            _ = await existing.value
            if isCoreRunning { return true }
            if isShuttingDown || isReloadingAfterRestore { return false }
        }
        return await applyConfiguration(showErrors: showErrors)
    }

    private func resolveCoreBinary() -> URL? {
        if let found = paths.locateCore(named: verge.clashCore) { return found }
        if let fallback = paths.locateCore(named: "verge-mihomo") { return fallback }
        return paths.locateCore(named: "mihomo")
    }

    private func startCore(rendered: RenderedRuntimeConfig, showErrors: Bool) async -> Bool {
        guard !isShuttingDown else { return false }
        guard currentProfile != nil else {
            coreState = .failed(Localization.shared.t("native.core.noProfile"))
            return false
        }
        guard let executable = resolveCoreBinary() else {
            corePath = ""
            coreState = .failed(Localization.shared.t("native.core.missing.description"))
            appendLog(level: "error", category: "Core", message: "Mihomo core was not found")
            if showErrors { showToast(Localization.shared.t("native.core.missing.title"), style: .warning) }
            return false
        }
        corePath = executable.path
        coreFailureHandled = false
        coreState = .starting
        appendLog(level: "info", category: "Core", message: "Starting core: \(executable.path)")
        do {
            try coreManager.start(executable: executable, configuration: paths.runtimeConfigFile, home: paths.home)
        } catch {
            coreState = .failed(error.localizedDescription)
            if showErrors { showError(error, prefix: Localization.shared.t("native.core.failed")) }
            return false
        }

        // Wait until the controller API answers, which means the configuration loaded successfully.
        var readyVersion: MihomoVersion?
        let client = api
        for _ in 0..<50 {
            if Task.isCancelled { break }
            if case .failed = coreManager.currentState { break }
            if let version = try? await client.version() {
                readyVersion = version
                break
            }
            try? await Task.sleep(nanoseconds: 160_000_000)
        }
        guard let readyVersion, case .running = coreManager.currentState else {
            let failure: String
            if case .failed(let message) = coreManager.currentState {
                failure = message
            } else {
                failure = "Core did not become ready. Check the runtime config and core logs."
            }
            coreFailureHandled = true
            await coreManager.stop()
            coreState = .failed(failure)
            coreStartedAt = nil
            stopStreams()
            if showErrors { showError(AppError(failure), prefix: Localization.shared.t("native.core.failed")) }
            return false
        }

        coreVersion = readyVersion.version
        coreState = .running
        coreStartedAt = Date()
        appendLog(level: "info", category: "Core", message: "Core ready: mihomo \(readyVersion.version)")
        await didCoreBecomeReady(rendered: rendered)
        return true
    }

    private func didCoreBecomeReady(rendered: RenderedRuntimeConfig) async {
        startStreams()
        startPolling()
        await refreshProxies(silent: true)
        await restoreSelectedNodes()
        await refreshRules(silent: true)
        await refreshConnectionSnapshot()
        if verge.enableSystemProxy {
            await applySystemProxy(enabled: true, silent: true)
        }
        runStartupScriptIfNeeded()
    }

    private func restoreSelectedNodes() async {
        guard let profile = currentProfile, !profile.selected.isEmpty else { return }
        let client = api
        var restored = false
        for (group, node) in profile.selected {
            guard let groupNode = proxySnapshot.proxies[group], let members = groupNode.all, members.contains(node) else { continue }
            if groupNode.now == node { continue }
            do {
                try await client.selectProxy(group: group, name: node)
                restored = true
            } catch {
                appendLog(level: "warning", category: "Proxy", message: "Could not restore \(group) → \(node): \(error.localizedDescription)")
            }
        }
        if restored {
            try? await Task.sleep(nanoseconds: 200_000_000)
            await refreshProxies(silent: true)
        }
    }

    private func runStartupScriptIfNeeded() {
        let script = verge.startupScript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !script.isEmpty, FileManager.default.isExecutableFile(atPath: script) else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script]
        var env = ProcessInfo.processInfo.environment
        let proxyHost = verge.proxyHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "127.0.0.1" : verge.proxyHost
        env["CLASH_VERGE_PROXY"] = "http://\(proxyHost):\(clash.mixedPort)"
        process.environment = env
        do {
            try process.run()
            appendLog(level: "info", category: "App", message: "Started startup script: \(script)")
        } catch {
            appendLog(level: "warning", category: "App", message: "Startup script failed: \(error.localizedDescription)")
        }
    }

    func resetRuntimeState() {
        stopStreams()
        pollingTask?.cancel()
        pollingTask = nil
        proxySnapshot = .empty
        proxyDelays = [:]
        testingGroups = []
        testingAllProxies = false
        updatingProviders = []
        rules = []
        ruleProviders = []
        updatingRuleProviders = []
        connections = .empty
        traffic = .zero
        memory = .zero
        trafficHistory = []
        lastTrafficTotals = nil
        lastTrafficDate = .distantPast
        lastMemoryDate = .distantPast
        lastMemoryPoll = .distantPast
    }

    func stopCore(disableSystemProxy: Bool = true) async {
        _ = await serializeLifecycle(allowDuringLoadFailure: true) { [weak self] in
            guard let self else { return false }
            await self.performStopCore(disableSystemProxy: disableSystemProxy)
            return true
        }
    }

    private func performStopCore(disableSystemProxy: Bool) async {
        let wasActive: Bool
        switch coreState {
        case .running, .starting, .stopping: wasActive = true
        default: wasActive = false
        }
        if wasActive {
            coreState = .stopping
            coreStartedAt = nil
            appendLog(level: "info", category: "Core", message: "Stopping core")
        }
        stopStreams()
        pollingTask?.cancel()
        pollingTask = nil
        if disableSystemProxy {
            let proxyStatus = await systemProxyService.status()
            if verge.enableSystemProxy || (proxyStatus.enabled && proxyStatus.port == clash.mixedPort) {
                await applySystemProxy(enabled: false, silent: true)
            }
        }
        await coreManager.stop()
        coreState = .stopped
        coreStartedAt = nil
        resetRuntimeState()
    }

    @discardableResult
    func restartCore() async -> Bool {
        guard currentProfile != nil else {
            showToast(Localization.shared.t("native.core.noProfile"), style: .warning)
            return false
        }
        return await applyConfiguration()
    }

    /// Single gate for every core lifecycle mutation. Waits for an in-flight operation,
    /// then runs the new operation while no other start/stop/apply can interleave.
    private func serializeLifecycle(allowDuringLoadFailure: Bool = false, _ operation: @escaping @MainActor () async -> Bool) async -> Bool {
        if isShuttingDown || isReloadingAfterRestore { return false }
        if hasConfigLoadFailure && !allowDuringLoadFailure { return false }
        while let existing = applyTask {
            _ = await existing.value
            if isShuttingDown || isReloadingAfterRestore { return false }
            if hasConfigLoadFailure && !allowDuringLoadFailure { return false }
        }
        let task = Task { @MainActor in
            await operation()
        }
        applyTask = task
        let result = await task.value
        if applyTask == task { applyTask = nil }
        return result
    }

    @discardableResult
    func applyConfiguration(showErrors: Bool = true) async -> Bool {
        guard !hasConfigLoadFailure else { return false }
        return await serializeLifecycle {
            await self.performApplyConfiguration(showErrors: showErrors)
        }
    }

    private func performApplyConfiguration(showErrors: Bool) async -> Bool {
        isApplyingConfig = true
        defer { isApplyingConfig = false }
        guard !isShuttingDown else { return false }
        guard currentProfile != nil else {
            await performStopCore(disableSystemProxy: true)
            return false
        }
        let rendered: RenderedRuntimeConfig
        do {
            rendered = try await renderRuntimeConfig()
        } catch {
            appendLog(level: "error", category: "Config", message: "Configuration error: \(error.localizedDescription)")
            if showErrors { showError(error) }
            return false
        }
        stopStreams()
        pollingTask?.cancel()
        pollingTask = nil
        coreState = .stopping
        coreStartedAt = nil
        await coreManager.stop()
        resetRuntimeState()
        let ok = await startCore(rendered: rendered, showErrors: showErrors)
        if !ok {
            // Never leave macOS pointing its proxy settings at a dead mixed port.
            let proxyStatus = await systemProxyService.status()
            if verge.enableSystemProxy || (proxyStatus.enabled && proxyStatus.port == clash.mixedPort) {
                await applySystemProxy(enabled: false, silent: true)
            }
        }
        return ok
    }

    func handleCoreManagerState(_ state: CoreRunState) {
        switch state {
        case .failed(let message):
            guard !coreFailureHandled else { return }
            coreFailureHandled = true
            coreState = .failed(message)
            coreStartedAt = nil
            resetRuntimeState()
            appendLog(level: "error", category: "Core", message: "Core stopped unexpectedly: \(message)")
            Task { [weak self] in
                guard let self else { return }
                let proxyStatus = await self.systemProxyService.status()
                if self.verge.enableSystemProxy || (proxyStatus.enabled && proxyStatus.port == self.clash.mixedPort) {
                    await self.applySystemProxy(enabled: false, silent: true)
                }
            }
            showToast(Localization.shared.t("native.core.failed"), style: .error, duration: 4.5)
        case .stopped:
            if case .running = coreState {
                coreState = .stopped
                coreStartedAt = nil
                resetRuntimeState()
            }
        default:
            break
        }
    }

    func handleCoreStdout(_ message: CoreLogMessage) {
        coreLogger.log(level: message.level, category: "Core", message: message.payload)
        appendCoreLog(level: message.level, message: message.payload, fromWebSocket: false)
    }

    func handleCoreStreamLog(_ message: CoreLogMessage) {
        coreLogger.log(level: message.level, category: "Core", message: message.payload)
        appendCoreLog(level: message.level, message: message.payload, fromWebSocket: true)
    }

    // MARK: Streams & polling

    private func startStreams() {
        stopStreams()
        guard isCoreRunning else { return }
        let stream = MihomoStream(host: effectiveControllerHost, port: clash.controllerPort, secret: clash.secret)
        activeStream = stream

        let trafficTask = Task.detached(priority: .utility) { [self] in
            for await text in stream.messages(for: .traffic) {
                if Task.isCancelled { break }
                guard let sample = MihomoStream.parseTraffic(text) else { continue }
                await handleTrafficSample(sample, source: "ws")
            }
        }
        let memoryTask = Task.detached(priority: .utility) { [self] in
            for await text in stream.messages(for: .memory) {
                if Task.isCancelled { break }
                guard let sample = MihomoStream.parseMemory(text) else { continue }
                await updateMemoryFromStream(sample)
            }
        }
        let level = clash.logLevel == "warning" ? "warning" : clash.logLevel
        let logsTask = Task.detached(priority: .utility) { [self] in
            for await text in stream.messages(for: .logs(level: level)) {
                if Task.isCancelled { break }
                guard let message = MihomoStream.parseLog(text) else { continue }
                await handleCoreStreamLogFromStream(message)
            }
        }
        streamTasks = [trafficTask, memoryTask, logsTask]
    }

    private nonisolated func updateMemoryFromStream(_ sample: MemorySample) async {
        await MainActor.run {
            memory = sample
            lastMemoryDate = Date()
        }
    }

    private nonisolated func handleCoreStreamLogFromStream(_ message: CoreLogMessage) async {
        await MainActor.run { handleCoreStreamLog(message) }
    }

    @discardableResult
    func restartStreams() -> Bool {
        startStreams()
        return true
    }



    func stopStreams() {
        // Finish the streams before cancelling consumers: AsyncStream.next() does not
        // observe task cancellation on its own and would otherwise wait for a frame.
        activeStream?.invalidate()
        activeStream = nil
        streamTasks.forEach { $0.cancel() }
        streamTasks.removeAll()
    }

    func handleTrafficSample(_ sample: TrafficSample, source: String) {
        traffic = sample
        lastTrafficDate = Date()
        guard let last = trafficHistory.last else {
            trafficHistory.append(TrafficPoint(date: Date(), upload: sample.upload, download: sample.download))
            return
        }
        if Date().timeIntervalSince(last.date) >= 0.9 {
            trafficHistory.append(TrafficPoint(date: Date(), upload: sample.upload, download: sample.download))
            if trafficHistory.count > 150 { trafficHistory.removeFirst(trafficHistory.count - 150) }
        }
    }

    private func startPolling() {
        pollingTask?.cancel()
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.isCoreRunning else {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    continue
                }
                if self.shouldPollConnections() {
                    await self.refreshConnectionSnapshot()
                    await self.pollFallbackMetrics()
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    /// Polls only while the window is visible, the app is active, and a page that
    /// actually shows connections or traffic totals is on screen.
    private func shouldPollConnections() -> Bool {
        guard !connectionsPaused else { return false }
        guard currentPage == .home || currentPage == .connections else { return false }
        let windowVisible = NSApp.windows.contains { window in
            window.isVisible && !window.isMiniaturized && !(window is NSPanel)
        }
        return windowVisible && NSApp.isActive
    }

    private func pollFallbackMetrics() async {
        let snapshot = connections
        let now = Date()
        if now.timeIntervalSince(lastTrafficDate) > 2.6 {
            if let previous = lastTrafficTotals {
                let elapsed = now.timeIntervalSince(previous.date)
                if elapsed > 0.2 {
                    let upDelta = max(0, snapshot.uploadTotal - previous.up)
                    let downDelta = max(0, snapshot.downloadTotal - previous.down)
                    let sample = TrafficSample(upload: Int(Double(upDelta) / elapsed), download: Int(Double(downDelta) / elapsed))
                    handleTrafficSample(sample, source: "poll")
                }
            }
            lastTrafficTotals = (snapshot.uploadTotal, snapshot.downloadTotal, now)
        } else {
            lastTrafficTotals = (snapshot.uploadTotal, snapshot.downloadTotal, now)
        }
        // Only fall back to `ps` when the memory WebSocket has been silent for a while,
        // and at most once every five seconds.
        if now.timeIntervalSince(lastMemoryDate) > 5,
           now.timeIntervalSince(lastMemoryPoll) > 5,
           let pid = coreManager.currentPID {
            lastMemoryPoll = now
            if let rss = await Self.processMemoryBytes(pid: pid) {
                memory = MemorySample(inUse: rss, osLimit: memory.osLimit)
            }
        }
    }

    private static func processMemoryBytes(pid: Int32) async -> UInt64? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/ps")
                process.arguments = ["-o", "rss=", "-p", String(pid)]
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                    process.waitUntilExit()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if let kb = UInt64(text) {
                        continuation.resume(returning: kb * 1024)
                    } else {
                        continuation.resume(returning: nil)
                    }
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    func refreshConnectionSnapshot() async {
        guard isCoreRunning else { return }
        do {
            let snapshot = try await api.connectionsSnapshot()
            if !connectionsPaused {
                connections = snapshot
            }
        } catch {
            // Keep the last snapshot while the core is busy or restarting.
        }
    }

    // MARK: System proxy

    /// If macOS still points at our mixed port while no core is running, restore direct mode.
    func disableStaleSystemProxyIfNeeded() async {
        let status = await systemProxyService.status()
        guard status.enabled, status.port == clash.mixedPort else { return }
        let host = verge.proxyHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "127.0.0.1" : verge.proxyHost
        _ = try? await systemProxyService.setEnabled(false, host: host, port: clash.mixedPort, bypass: systemProxyBypassList)
        if verge.enableSystemProxy {
            verge.enableSystemProxy = false
            if !vergeLoadFailed { try? store.saveVerge(verge) }
        }
        await refreshSystemProxyStatus()
    }

    func refreshSystemProxyStatus() async {
        let status = await systemProxyService.status()
        systemProxyStatus = status
        if let service = status.networkService {
            primaryNetworkService = service
        } else {
            primaryNetworkService = await systemProxyService.primaryNetworkService()
        }
    }

    func setSystemProxy(_ enabled: Bool) async {
        if rejectIfConfigLoadFailed() { return }
        if enabled && !isCoreRunning {
            showToast(Localization.shared.t("settings.feedback.errors.sysproxy.coreNotReady"), style: .warning, duration: 4)
            return
        }
        await applySystemProxy(enabled: enabled, silent: false)
    }

    func applySystemProxy(enabled: Bool, silent: Bool) async {
        guard !isReloadingAfterRestore, !isApplyingSystemProxy else { return }
        isApplyingSystemProxy = true
        defer { isApplyingSystemProxy = false }
        let host = verge.proxyHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "127.0.0.1" : verge.proxyHost
        do {
            try await systemProxyService.setEnabled(enabled, host: host, port: clash.mixedPort, bypass: systemProxyBypassList)
            guard !isReloadingAfterRestore, !isShuttingDown else { return }
            verge.enableSystemProxy = enabled
            if !vergeLoadFailed { try? store.saveVerge(verge) }
            await refreshSystemProxyStatus()
            if !silent {
                let key = enabled ? "home.components.proxyTun.status.systemProxyEnabled" : "home.components.proxyTun.status.systemProxyDisabled"
                showToast(Localization.shared.t(key), style: enabled ? .success : .info)
            }
        } catch {
            let actual = await systemProxyService.status()
            guard !isReloadingAfterRestore, !isShuttingDown else { return }
            if enabled {
                // Enabling failed part-way: try to restore the OS to direct mode.
                if actual.enabled {
                    _ = try? await systemProxyService.setEnabled(false, host: host, port: clash.mixedPort, bypass: systemProxyBypassList)
                }
                guard !isReloadingAfterRestore, !isShuttingDown else { return }
                verge.enableSystemProxy = false
            } else {
                // Disabling failed (for example the admin prompt was cancelled); keep the
                // preference so cleanup is retried instead of silently forgetting it.
                verge.enableSystemProxy = actual.enabled
            }
            if !vergeLoadFailed { try? store.saveVerge(verge) }
            await refreshSystemProxyStatus()
            appendLog(level: "error", category: "SystemProxy", message: error.localizedDescription)
            if !silent { showError(error) }
        }
    }

    // MARK: TUN

    func setTunMode(_ enabled: Bool) async {
        if rejectIfConfigLoadFailed() { return }
        guard !isCoreBusy, !isApplyingConfig, !isShuttingDown else { return }
        let previousVerge = verge
        let previousClash = clash
        if enabled && previousVerge.enableSystemProxy {
            // TUN and the HTTP system proxy are mutually exclusive; restore the OS
            // proxy settings first so traffic is never pointed at a dead port.
            await applySystemProxy(enabled: false, silent: true)
            if isReloadingAfterRestore || isShuttingDown { return }
        }
        var updatedVerge = verge
        updatedVerge.enableTunMode = enabled
        var updatedClash = clash
        updatedClash.tunEnabled = enabled
        if enabled && updatedClash.tunStack.isEmpty { updatedClash.tunStack = "system" }
        verge = updatedVerge
        clash = updatedClash
        verge.enableSystemProxy = enabled ? false : verge.enableSystemProxy
        do {
            try store.saveVerge(verge)
            try store.saveClash(clash)
        } catch {
            showError(error)
            verge = previousVerge
            clash = previousClash
            return
        }
        appendLog(level: "info", category: "Core", message: "TUN mode \(enabled ? "enabled" : "disabled")")
        let ok = await applyConfiguration()
        if isReloadingAfterRestore || isShuttingDown { return }
        if !ok {
            // TUN failed (often missing privileges) or the restart failed; restore the
            // previous configuration so networking and the toggle stay consistent.
            verge = previousVerge
            verge.enableTunMode = previousVerge.enableTunMode
            clash = previousClash
            clash.tunEnabled = previousClash.tunEnabled
            try? store.saveVerge(verge)
            try? store.saveClash(clash)
            _ = await applyConfiguration()
            if enabled {
                showToast(Localization.shared.t("settings.feedback.errors.clash.configUpdateFailed"), style: .error, duration: 4.5)
            }
        }
    }

    // MARK: Mode

    func switchMode(_ mode: ClashMode) async {
        if rejectIfConfigLoadFailed() { return }
        guard mode != proxyMode || clash.mode != mode else { return }
        let previousMode = proxyMode
        do {
            try await api.updateConfig(["mode": mode.rawValue])
            guard !isReloadingAfterRestore, !isShuttingDown else { return }
            clash.mode = mode
            proxyMode = mode
            try? store.saveClash(clash)
            if verge.autoCloseConnection { await closeAllConnections(showToast: false) }
            guard !isReloadingAfterRestore, !isShuttingDown else { return }
            await refreshProxies(silent: true)
            showToast(Localization.shared.t(mode.titleKey), style: .success, duration: 1.6)
        } catch {
            proxyMode = previousMode
            guard !isReloadingAfterRestore, !isShuttingDown else { return }
            showError(error, prefix: Localization.shared.t("settings.feedback.errors.clash.modeUpdateFailed"))
        }
    }

    // MARK: Core binary selection

    func chooseCoreBinary() async {
        let panel = NSOpenPanel()
        panel.title = Localization.shared.t("native.core.chooseBinary")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        guard panel.runModal() == .OK, let source = panel.url else { return }
        let coreDirectory = paths.coreDirectory
        let destination = coreDirectory.appendingPathComponent("mihomo")
        do {
            // Stage first, set permissions, then atomically replace so a failed copy never
            // destroys a working core binary (including selecting the current file).
            try await Task.detached(priority: .userInitiated) {
                let fm = FileManager.default
                try fm.createDirectory(at: coreDirectory, withIntermediateDirectories: true)
                let staged = coreDirectory.appendingPathComponent(".mihomo-staged-\(UUID().uuidString)")
                defer { try? fm.removeItem(at: staged) }
                try fm.copyItem(at: source, to: staged)
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: staged.path)
                if fm.fileExists(atPath: destination.path) {
                    _ = try fm.replaceItemAt(destination, withItemAt: staged)
                } else {
                    try fm.moveItem(at: staged, to: destination)
                }
            }.value
            corePath = destination.path
            appendLog(level: "info", category: "Core", message: "Selected core binary: \(destination.path)")
            if currentProfile != nil {
                let ok = await applyConfiguration()
                if ok {
                    showToast(Localization.shared.t("shared.feedback.notifications.common.saveSuccess"), style: .success)
                }
            } else {
                showToast(Localization.shared.t("shared.feedback.notifications.common.saveSuccess"), style: .success)
            }
        } catch {
            showError(error)
        }
    }

    func copyEnvironmentExport() {
        let host = verge.proxyHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "127.0.0.1" : verge.proxyHost
        let port = clash.mixedPort
        let http = "http://\(host):\(port)"
        let socks = "socks5h://\(host):\(port)"
        let text: String
        switch verge.envType {
        case "fish":
            text = "set -gx http_proxy \(http)\nset -gx https_proxy \(http)\nset -gx all_proxy \(socks)\nset -gx HTTP_PROXY \(http)\nset -gx HTTPS_PROXY \(http)\nset -gx ALL_PROXY \(socks)"
        case "nushell":
            text = "$env.http_proxy = \"\(http)\"\n$env.https_proxy = \"\(http)\"\n$env.all_proxy = \"\(socks)\"\n$env.HTTP_PROXY = \"\(http)\"\n$env.HTTPS_PROXY = \"\(http)\"\n$env.ALL_PROXY = \"\(socks)\""
        default:
            text = "export http_proxy=\(http)\nexport https_proxy=\(http)\nexport all_proxy=\(socks)\nexport HTTP_PROXY=\(http)\nexport HTTPS_PROXY=\(http)\nexport ALL_PROXY=\(socks)"
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showToast(Localization.shared.t("shared.feedback.notifications.common.copySuccess"), style: .success, duration: 1.6)
    }

    func copyToClipboard(_ text: String, toast: String? = nil) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        if let toast { showToast(toast, style: .success, duration: 1.6) }
    }

    func openDirectory(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    // MARK: Shutdown

    func shutdown() async {
        guard !isShuttingDown else { return }
        isShuttingDown = true
        let inFlightApply = applyTask
        schedulerTask?.cancel()
        schedulerTask = nil
        stopStreams()
        pollingTask?.cancel()
        pollingTask = nil
        if let inFlightApply { _ = await inFlightApply.value }

        let proxyStatus = await systemProxyService.status()
        let pointsAtOurPort = proxyStatus.enabled && proxyStatus.port == clash.mixedPort
        if verge.enableSystemProxy || pointsAtOurPort {
            let host = verge.proxyHost.isEmpty ? "127.0.0.1" : verge.proxyHost
            _ = try? await systemProxyService.setEnabled(false, host: host, port: clash.mixedPort, bypass: systemProxyBypassList)
        }
        await coreManager.stop(timeout: 2.5)
        if !vergeLoadFailed {
            try? store.saveVerge(verge)
        } else {
            appendLog(level: "warning", category: "App", message: "verge.yaml failed to load; original file preserved")
        }
        if !clashLoadFailed {
            try? store.saveClash(clash)
        } else {
            appendLog(level: "warning", category: "App", message: "config.yaml failed to load; original file preserved")
        }
        appendLog(level: "info", category: "App", message: "Clash Verge stopped")
    }
}

// MARK: - Off-main rendering job

private struct RuntimeRenderJob: Sendable {
    let baseText: String
    let profileName: String
    let profileUID: String
    let globalMergeText: String
    let globalScript: String
    let profileMergeText: String
    let profileScript: String
    let rulesText: String
    let proxiesText: String
    let groupsText: String
    let clash: ClashConfig
    let verge: VergeConfig
    let dnsText: String?
    let dnsOverrideEnabled: Bool

    static func parseMapping(_ text: String) throws -> YAMLValue? {
        let meaningful = text.split(separator: "\n").contains { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return !trimmed.isEmpty && !trimmed.hasPrefix("#")
        }
        guard meaningful else { return nil }
        let parsed = try YAMLValue.parse(text)
        guard parsed.objectValue != nil else { throw AppError("Expected a YAML mapping") }
        return parsed
    }

    static func render(_ job: RuntimeRenderJob) throws -> RenderedRuntimeConfig {
        guard let baseConfig = try? YAMLValue.parse(job.baseText), baseConfig.objectValue != nil else {
            throw AppError("Active profile is not a valid YAML mapping")
        }
        var dnsConfig: YAMLValue?
        if job.dnsOverrideEnabled, let dnsText = job.dnsText {
            dnsConfig = try? YAMLValue.parse(dnsText)
        }

        // The native app always talks to mihomo over its loopback HTTP controller. The
        // "external controller" switch only decides whether mihomo binds beyond localhost.
        var runtimeClash = job.clash
        let port = job.clash.controllerPort
        if !job.verge.enableExternalController {
            runtimeClash.mapping["external-controller"] = .string("127.0.0.1:\(port)")
        } else {
            let configured = job.clash.externalController.trimmingCharacters(in: .whitespacesAndNewlines)
            runtimeClash.mapping["external-controller"] = .string(configured.isEmpty ? "127.0.0.1:\(port)" : configured)
        }
        var runtimeVerge = job.verge
        runtimeVerge.enableExternalController = true

        let input = RuntimeRenderInput(
            profileConfig: baseConfig,
            profileName: job.profileName,
            globalMerge: try parseMapping(job.globalMergeText),
            globalScript: job.globalScript,
            profileMerge: try parseMapping(job.profileMergeText),
            profileScript: job.profileScript,
            rulesOverride: try parseMapping(job.rulesText),
            proxiesOverride: try parseMapping(job.proxiesText),
            groupsOverride: try parseMapping(job.groupsText),
            clashConfig: runtimeClash,
            verge: runtimeVerge,
            profileUID: job.profileUID,
            dnsConfig: dnsConfig,
            dnsOverrideEnabled: job.dnsOverrideEnabled
        )
        return try ConfigRenderer.render(input)
    }
}

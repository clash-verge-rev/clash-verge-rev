import Foundation
import ClashVergeCore

extension AppModel {
    // MARK: Proxies

    func refreshProxies(silent: Bool = false) async {
        guard isCoreRunning else {
            if !silent { showToast(Localization.shared.t("native.core.notRunning"), style: .warning) }
            return
        }
        let client = api
        do {
            let proxies = try await client.proxies()
            let providers = (try? await client.proxyProviders()) ?? proxySnapshot.providers
            let groups = proxies.values
                .filter { $0.all != nil && $0.hidden != true }
                .sorted { lhs, rhs in
                    if lhs.name == "GLOBAL" { return false }
                    if rhs.name == "GLOBAL" { return true }
                    return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
                }
            var snapshot = ProxyViewSnapshot()
            snapshot.proxies = proxies
            snapshot.groups = groups
            snapshot.providers = providers
            proxySnapshot = snapshot
            // Refresh all derived delays in one publish so large groups do not trigger hundreds of view updates.
            var delays = proxyDelays
            for (name, node) in proxies {
                if let delay = node.latestDelay, delay > 0 {
                    switch delays[name] {
                    case .none, .idle, .success:
                        delays[name] = .success(delay)
                    default:
                        break
                    }
                }
            }
            if delays != proxyDelays { proxyDelays = delays }
        } catch {
            if !silent { showError(error) }
        }
    }

    func selectProxy(group: String, nodeName: String) async -> Bool {
        if rejectIfConfigLoadFailed() { return false }
        guard isCoreRunning else {
            showToast(Localization.shared.t("native.core.notRunning"), style: .warning)
            return false
        }
        guard let groupNode = proxySnapshot.proxies[group], let members = groupNode.all, members.contains(nodeName) else {
            return false
        }
        do {
            try await api.selectProxy(group: group, name: nodeName)
            guard !isReloadingAfterRestore, !hasConfigLoadFailure else { return false }
            var snapshot = proxySnapshot
            snapshot.proxies[group] = ProxyNode(
                name: groupNode.name,
                type: groupNode.type,
                now: nodeName,
                all: groupNode.all,
                history: groupNode.history,
                alive: groupNode.alive,
                hidden: groupNode.hidden,
                icon: groupNode.icon,
                testUrl: groupNode.testUrl,
                udp: groupNode.udp,
                xudp: groupNode.xudp
            )
            proxySnapshot = snapshot
            if let profile = currentProfile {
                profiles = (try? await profileService.recordSelection(uid: profile.uid, group: group, node: nodeName)) ?? profiles
            }
            if verge.autoCloseConnection {
                await closeAllConnections(showToast: false)
            }
            Task {
                try? await Task.sleep(nanoseconds: 250_000_000)
                await self.refreshProxies(silent: true)
            }
            return true
        } catch {
            showError(error)
            return false
        }
    }

    func latencyTestURL() -> String {
        let configured = verge.defaultLatencyTest.trimmingCharacters(in: .whitespacesAndNewlines)
        return configured.isEmpty ? ClashDefaults.latencyTestURL : configured
    }

    func latencyTimeout() -> Int {
        max(500, verge.defaultLatencyTimeout)
    }

    func testDelay(name: String, url: String? = nil, timeout: Int? = nil) async {
        guard isCoreRunning else { return }
        if case .testing = proxyDelays[name] { return }
        let profileUID = currentProfile?.uid
        proxyDelays[name] = .testing
        let target = url ?? latencyTestURL()
        let limit = timeout ?? latencyTimeout()
        let result: DelayState
        do {
            let delay = try await api.delay(for: name, url: target, timeout: limit)
            result = delay > 0 ? .success(delay) : .timeout
        } catch let error as MihomoAPIError {
            if error.isTimeout {
                result = .timeout
            } else if case .httpStatus(let code, let message) = error, code == 503 || code == 504 || message.lowercased().contains("timeout") {
                result = .timeout
            } else {
                result = .failed(error.localizedDescription)
            }
        } catch {
            result = .failed(error.localizedDescription)
        }
        // Ignore results from a previous core/profile session.
        guard isCoreRunning, currentProfile?.uid == profileUID else { return }
        proxyDelays[name] = result
    }

    private func isBuiltInPolicy(_ name: String) -> Bool {
        let upper = name.uppercased()
        return upper == "DIRECT" || upper == "COMPATIBLE" || upper.hasPrefix("REJECT") || upper.hasPrefix("PASS")
    }

    func testGroupDelays(groupName: String) async {
        guard isCoreRunning else {
            showToast(Localization.shared.t("native.core.notRunning"), style: .warning)
            return
        }
        guard !testingGroups.contains(groupName), let group = proxySnapshot.groups.first(where: { $0.name == groupName }) else { return }
        let members = (group.all ?? []).filter { member in
            guard let node = proxySnapshot.proxies[member] else { return false }
            return node.all == nil && !isBuiltInPolicy(member)
        }
        guard !members.isEmpty else { return }
        testingGroups.insert(groupName)
        defer { testingGroups.remove(groupName) }
        await testDelaysConcurrently(names: members, batchSize: 6)
    }

    func testAllProxies() async {
        guard isCoreRunning else {
            showToast(Localization.shared.t("native.core.notRunning"), style: .warning)
            return
        }
        guard !testingAllProxies else { return }
        let names = proxySnapshot.proxies.values.filter { node in
            node.all == nil && !isBuiltInPolicy(node.name)
        }.map(\.name)
        guard !names.isEmpty else { return }
        testingAllProxies = true
        defer { testingAllProxies = false }
        await testDelaysConcurrently(names: names, batchSize: 8)
    }

    private func testDelaysConcurrently(names: [String], batchSize: Int) async {
        var index = 0
        while index < names.count {
            let batch = Array(names[index..<min(index + batchSize, names.count)])
            await withTaskGroup(of: Void.self) { group in
                for name in batch {
                    group.addTask { @MainActor [weak self] in
                        await self?.testDelay(name: name)
                    }
                }
                await group.waitForAll()
            }
            index += batchSize
        }
    }

    // MARK: Proxy providers

    @discardableResult
    func updateProvider(name: String) async -> Bool {
        guard isCoreRunning, !updatingProviders.contains(name) else { return false }
        updatingProviders.insert(name)
        defer { updatingProviders.remove(name) }
        do {
            try await api.updateProxyProvider(name: name)
            await refreshProxies(silent: true)
            showToast(Localization.shared.t("native.proxies.providers.updated"), style: .success, duration: 1.8)
            return true
        } catch {
            showError(error)
            return false
        }
    }

    func healthCheckProvider(name: String) async {
        guard isCoreRunning, !updatingProviders.contains(name) else { return }
        updatingProviders.insert(name)
        defer { updatingProviders.remove(name) }
        do {
            try await api.healthCheckProxyProvider(name: name, url: latencyTestURL(), timeout: latencyTimeout())
            await refreshProxies(silent: true)
        } catch {
            showError(error)
        }
    }

    func updateAllProviders() async {
        let names = proxySnapshot.providers.map(\.name)
        guard !names.isEmpty else {
            showToast(Localization.shared.t("proxies.feedback.notifications.provider.none"), style: .info)
            return
        }
        var failures = 0
        for name in names where !updatingProviders.contains(name) {
            if !(await updateProvider(name: name)) { failures += 1 }
        }
        if failures == 0 {
            showToast(Localization.shared.t("proxies.feedback.notifications.provider.allUpdated"), style: .success)
        } else {
            showToast(String(format: Localization.shared.t("proxies.feedback.notifications.provider.genericError"), "\(failures)"), style: .warning, duration: 4)
        }
    }

    // MARK: Rules

    func refreshRules(silent: Bool = false) async {
        guard isCoreRunning else { return }
        let client = api
        do {
            rules = try await client.rules()
            ruleProviders = (try? await client.ruleProviders()) ?? ruleProviders
        } catch {
            if !silent { showError(error) }
        }
    }

    func refreshRuleProviders() async {
        guard isCoreRunning else { return }
        do {
            ruleProviders = try await api.ruleProviders()
        } catch {
            showError(error)
        }
    }

    @discardableResult
    func updateRuleProvider(name: String) async -> Bool {
        guard isCoreRunning, !updatingRuleProviders.contains(name) else { return false }
        updatingRuleProviders.insert(name)
        defer { updatingRuleProviders.remove(name) }
        do {
            try await api.updateRuleProvider(name: name)
            await refreshRuleProviders()
            await refreshRules(silent: true)
            showToast(Localization.shared.t("rules.feedback.notifications.provider.updateSuccess", ["name": name]), style: .success, duration: 2)
            return true
        } catch {
            showError(error, prefix: Localization.shared.t("rules.feedback.notifications.provider.updateFailed", ["name": name, "message": ""]))
            return false
        }
    }

    func updateAllRuleProviders() async {
        let names = ruleProviders.map(\.name)
        guard !names.isEmpty else {
            showToast(Localization.shared.t("rules.feedback.notifications.provider.none"), style: .info)
            return
        }
        var failures = 0
        for name in names where !updatingRuleProviders.contains(name) {
            if !(await updateRuleProvider(name: name)) { failures += 1 }
        }
        if failures == 0 {
            showToast(Localization.shared.t("rules.feedback.notifications.provider.allUpdated"), style: .success)
        } else {
            showToast(String(format: Localization.shared.t("rules.feedback.notifications.provider.genericError"), "\(failures)"), style: .warning, duration: 4)
        }
    }

    // MARK: Connections

    func closeConnection(id: String) async {
        guard isCoreRunning else { return }
        do {
            try await api.closeConnection(id: id)
            connections = ConnectionsSnapshot(
                downloadTotal: connections.downloadTotal,
                uploadTotal: connections.uploadTotal,
                connections: connections.connections.filter { $0.id != id }
            )
        } catch {
            showError(error)
        }
    }

    func closeAllConnections(showToast: Bool = true) async {
        guard isCoreRunning else { return }
        do {
            try await api.closeAllConnections()
            connections = ConnectionsSnapshot(downloadTotal: connections.downloadTotal, uploadTotal: connections.uploadTotal, connections: [])
            if showToast { self.showToast(Localization.shared.t("shared.actions.closeAll"), style: .success, duration: 1.5) }
        } catch {
            if showToast { showError(error) }
        }
    }

    func updateGeoData() async {
        guard isCoreRunning else {
            showToast(Localization.shared.t("native.core.notRunning"), style: .warning)
            return
        }
        do {
            try await api.updateGeo()
            showToast(Localization.shared.t("settings.feedback.notifications.clash.geoDataUpdated"), style: .success)
        } catch {
            showError(error)
        }
    }
}

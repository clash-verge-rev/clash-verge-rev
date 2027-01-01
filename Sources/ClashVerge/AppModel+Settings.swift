import Foundation
import ClashVergeCore

extension AppModel {
    static let defaultDNSConfigTemplate = """
    dns:
      enable: true
      listen: 0.0.0.0:1053
      ipv6: true
      enhanced-mode: fake-ip
      fake-ip-range: 198.18.0.1/16
      fake-ip-filter:
        - "*.lan"
        - "*.local"
        - "localhost.ptlogin2.qq.com"
      default-nameserver:
        - 223.5.5.5
        - 119.29.29.29
      nameserver:
        - https://doh.pub/dns-query
        - https://dns.alidns.com/dns-query
      fallback:
        - https://dns.google/dns-query
        - https://cloudflare-dns.com/dns-query
    hosts: {}
    """

    // MARK: Clash runtime switches

    func setClashRuntimeBool(_ key: String, _ value: Bool) async {
        if rejectIfConfigLoadFailed() { return }
        let previous = clash
        clash.mapping[key] = .bool(value)
        do {
            try store.saveClash(clash)
        } catch {
            showError(error)
            clash = previous
            return
        }
        guard isCoreRunning else { return }
        do {
            try await api.updateConfig([key: value])
        } catch {
            guard !isReloadingAfterRestore, !isShuttingDown else { return }
            clash = previous
            try? store.saveClash(previous)
            showError(error, prefix: Localization.shared.t("settings.feedback.errors.clash.configUpdateFailed"))
        }
    }

    func setRuntimeLogLevel(_ level: String) async {
        if rejectIfConfigLoadFailed() { return }
        let previous = clash
        clash.logLevel = level
        do {
            try store.saveClash(clash)
        } catch {
            showError(error)
            clash = previous
            return
        }
        guard isCoreRunning else { return }
        do {
            try await api.updateConfig(["log-level": level])
            guard !isReloadingAfterRestore, !isShuttingDown else { return }
            restartStreams()
        } catch {
            guard !isReloadingAfterRestore, !isShuttingDown else { return }
            clash = previous
            try? store.saveClash(previous)
            showError(error, prefix: Localization.shared.t("settings.feedback.errors.clash.configUpdateFailed"))
        }
    }

    func setCoreVariant(_ variant: String) async {
        guard verge.clashCore != variant else { return }
        var copy = verge
        copy.clashCore = variant
        let saved = await commitVerge(copy)
        refreshSystemInfo()
        guard saved, isCoreRunning else { return }
        _ = await applyConfiguration()
    }

    // MARK: DNS override

    func toggleDNSOverride(_ enabled: Bool) async -> Bool {
        guard currentProfile != nil else {
            showToast(Localization.shared.t("native.core.noProfile"), style: .warning)
            return false
        }
        var content = store.loadDNSConfig()
        if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            content = AppModel.defaultDNSConfigTemplate
        }
        return await saveDNSOverride(enabled: enabled, content: content)
    }

    // MARK: System proxy settings

    func saveSystemProxySettings(host: String, useDefaultBypass: Bool, bypass: String) async -> Bool {
        if rejectIfConfigLoadFailed() { return false }
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else {
            showError(Localization.shared.t("settings.modals.sysproxy.messages.invalidProxyHost"))
            return false
        }
        let previous = verge
        var copy = verge
        copy.proxyHost = trimmedHost
        copy.useDefaultBypass = useDefaultBypass
        copy.systemProxyBypass = bypass
        verge = copy
        do {
            try store.saveVerge(copy)
        } catch {
            showError(error)
            verge = previous
            return false
        }
        if copy.enableSystemProxy && isCoreRunning {
            await applySystemProxy(enabled: true, silent: false)
            if isReloadingAfterRestore { return false }
            if !verge.enableSystemProxy {
                // Applying the proxy failed; the error toast is shown over the sheet.
                return false
            }
        }
        showToast(Localization.shared.t("shared.feedback.notifications.common.saveSuccess"), style: .success, duration: 1.6)
        return true
    }

}

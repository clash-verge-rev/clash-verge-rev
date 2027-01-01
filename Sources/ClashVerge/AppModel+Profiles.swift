import AppKit
import Foundation
import ClashVergeCore

extension AppModel {
    // MARK: Import & create

    @discardableResult
    func importRemoteProfile(url: String, name: String? = nil, desc: String? = nil, option: ProfileOption? = nil, useClashProxy: Bool = false) async -> Bool {
        if rejectIfConfigLoadFailed() { return false }
        guard !importingProfile else { return false }
        importingProfile = true
        defer { importingProfile = false }
        let wasEmpty = currentProfile == nil
        let localProxy: (host: String, port: Int)? = (useClashProxy && isCoreRunning) ? ("127.0.0.1", clash.mixedPort) : nil
        do {
            let item = try await profileService.importRemote(urlString: url, name: name, desc: desc, option: option, localProxy: localProxy)
            profiles = await profileService.snapshot()
            appendLog(level: "info", category: "Profile", message: "Imported subscription \(item.name)")
            showToast(Localization.shared.t("native.profiles.imported"), style: .success)
            if wasEmpty {
                _ = await applyConfiguration()
            }
            return true
        } catch {
            showError(error, prefix: Localization.shared.t("profiles.page.feedback.errors.importFailed"))
            return false
        }
    }

    @discardableResult
    func importLocalProfile(from fileURL: URL) async -> Bool {
        if rejectIfConfigLoadFailed() { return false }
        guard !importingProfile else { return false }
        importingProfile = true
        defer { importingProfile = false }
        let wasEmpty = currentProfile == nil
        do {
            let item = try await profileService.importLocal(fileURL: fileURL)
            profiles = await profileService.snapshot()
            appendLog(level: "info", category: "Profile", message: "Imported local profile \(item.name)")
            showToast(Localization.shared.t("native.profiles.imported"), style: .success)
            if wasEmpty { _ = await applyConfiguration() }
            return true
        } catch {
            showError(error, prefix: Localization.shared.t("profiles.page.feedback.errors.importFailed"))
            return false
        }
    }

    @discardableResult
    func createLocalProfile(name: String, contents: String) async -> Bool {
        if rejectIfConfigLoadFailed() { return false }
        guard !importingProfile else { return false }
        importingProfile = true
        defer { importingProfile = false }
        let wasEmpty = currentProfile == nil
        do {
            let item = try await profileService.createLocal(name: name, contents: contents)
            profiles = await profileService.snapshot()
            appendLog(level: "info", category: "Profile", message: "Created local profile \(item.name)")
            showToast(Localization.shared.t("native.profiles.created"), style: .success)
            if wasEmpty { _ = await applyConfiguration() }
            return true
        } catch {
            showError(error, prefix: Localization.shared.t("profiles.page.feedback.errors.createFailed"))
            return false
        }
    }

    // MARK: Activation

    @discardableResult
    func activateProfile(uid: String) async -> Bool {
        if rejectIfConfigLoadFailed() { return false }
        guard !isSwitchingProfile, profiles.current != uid else { return true }
        isSwitchingProfile = true
        activatingProfileUID = uid
        defer {
            isSwitchingProfile = false
            activatingProfileUID = nil
        }
        let previousUID = profiles.current
        do {
            profiles = try await profileService.setCurrent(uid: uid)
        } catch {
            showError(error)
            return false
        }
        appendLog(level: "info", category: "Profile", message: "Activating profile \(currentProfile?.name ?? uid)")
        // refresh selected nodes from new profile before starting
        let ok = await applyConfiguration()
        if isReloadingAfterRestore || isShuttingDown { return false }
        if !ok, let previousUID, previousUID != uid {
            if let restored = try? await profileService.setCurrent(uid: previousUID) {
                profiles = restored
            }
            _ = await applyConfiguration()
            return false
        }
        if ok {
            proxyDelays = [:]
            showToast(Localization.shared.t("profiles.page.feedback.notifications.profileSwitched"), style: .success)
            await refreshProxies(silent: true)
        }
        return ok
    }

    // MARK: Update

    func updateProfile(uid: String, viaProxy: Bool = false) async {
        if rejectIfConfigLoadFailed() { return }
        guard !updatingProfileUIDs.contains(uid) else { return }
        updatingProfileUIDs.insert(uid)
        defer { updatingProfileUIDs.remove(uid) }
        let localProxy: (host: String, port: Int)? = (viaProxy && isCoreRunning) ? ("127.0.0.1", clash.mixedPort) : nil
        do {
            let item = try await profileService.updateRemote(uid: uid, localProxy: localProxy)
            profiles = await profileService.snapshot()
            appendLog(level: "info", category: "Profile", message: "Updated profile \(item.name)")
            showToast(Localization.shared.t("native.profiles.updated"), style: .success)
            if profiles.current == uid { _ = await applyConfiguration() }
        } catch {
            showError(error, prefix: Localization.shared.t("profiles.page.feedback.errors.updateFailed"))
        }
    }

    func updateAllProfiles(viaProxy: Bool = false) async {
        if rejectIfConfigLoadFailed() { return }
        guard !isUpdatingAllProfiles else { return }
        isUpdatingAllProfiles = true
        defer { isUpdatingAllProfiles = false }
        let remote = profiles.userProfiles.filter { $0.type == .remote }
        var failures = 0
        var currentUpdated = false
        for item in remote {
            if updatingProfileUIDs.contains(item.uid) { continue }
            updatingProfileUIDs.insert(item.uid)
            let localProxy: (host: String, port: Int)? = ((viaProxy || item.option?.selfProxy == true) && isCoreRunning) ? ("127.0.0.1", clash.mixedPort) : nil
            do {
                _ = try await profileService.updateRemote(uid: item.uid, localProxy: localProxy)
                if profiles.current == item.uid { currentUpdated = true }
            } catch {
                failures += 1
                appendLog(level: "error", category: "Profile", message: "Update failed for \(item.name): \(error.localizedDescription)")
            }
            updatingProfileUIDs.remove(item.uid)
        }
        profiles = await profileService.snapshot()
        if currentUpdated { _ = await applyConfiguration() }
        if failures == 0 {
            showToast(Localization.shared.t("shared.feedback.notifications.saved"), style: .success)
        } else {
            showToast(Localization.shared.t("native.profiles.updateFailed", ["count": "\(failures)"]), style: .warning, duration: 4)
        }
    }

    // MARK: Delete & reorder

    func deleteProfile(uid: String) async {
        if rejectIfConfigLoadFailed() { return }
        let wasCurrent = profiles.current == uid
        do {
            let index = try await profileService.delete(uid: uid)
            profiles = index
            appendLog(level: "info", category: "Profile", message: "Deleted profile \(uid)")
            showToast(Localization.shared.t("native.profiles.deleted"), style: .info)
            if wasCurrent {
                if currentProfile != nil {
                    _ = await applyConfiguration()
                } else {
                    await stopCore(disableSystemProxy: true)
                }
            }
        } catch {
            showError(error, prefix: Localization.shared.t("profiles.page.feedback.errors.deleteFailed"))
        }
    }

    func moveProfile(uid: String, direction: Int) async {
        if rejectIfConfigLoadFailed() { return }
        let users = profiles.userProfiles
        guard let currentIndex = users.firstIndex(where: { $0.uid == uid }) else { return }
        let target = currentIndex + direction
        guard target >= 0, target < users.count else { return }
        do {
            profiles = try await profileService.move(uid: uid, toUserIndex: target)
        } catch {
            showError(error)
        }
    }

    func moveProfile(uid: String, before targetUID: String) async {
        if rejectIfConfigLoadFailed() { return }
        do {
            profiles = try await profileService.reorder(uid: uid, before: targetUID)
        } catch {
            showError(error)
        }
    }

    // MARK: Metadata & files

    func patchProfile(uid: String, name: String? = nil, desc: String? = nil, url: String? = nil, option: ProfileOption? = nil) async -> Bool {
        if rejectIfConfigLoadFailed() { return false }
        do {
            _ = try await profileService.patch(uid: uid, name: name, desc: desc, url: url, option: option)
            profiles = await profileService.snapshot()
            showToast(Localization.shared.t("shared.feedback.notifications.saved"), style: .success)
            return true
        } catch {
            showError(error)
            return false
        }
    }

    func readProfileFile(uid: String) async -> String? {
        try? await profileService.readFile(uid: uid)
    }

    func saveProfileFile(uid: String, contents: String) async -> Bool {
        if rejectIfConfigLoadFailed() { return false }
        do {
            try await profileService.saveFile(uid: uid, contents: contents)
            profiles = await profileService.snapshot()
            appendLog(level: "info", category: "Profile", message: "Saved profile \(uid)")
            if profiles.current == uid {
                return await applyConfiguration()
            }
            return true
        } catch {
            showError(error, prefix: Localization.shared.t("native.profiles.saveFailed"))
            return false
        }
    }

    func readRawFile(uid: String) async -> String? {
        try? await profileService.rawFile(uid: uid)
    }

    func saveRawFile(uid: String, contents: String) async -> Bool {
        if rejectIfConfigLoadFailed() { return false }
        do {
            try await profileService.saveRawFile(uid: uid, contents: contents)
            profiles = await profileService.snapshot()
            appendLog(level: "info", category: "Profile", message: "Saved extension \(uid)")
            let activeCompanionUIDs = Set(ProfileCompanionKind.allCases.compactMap { kind in
                currentProfile?.option?.companionUID(kind)
            })
            let affectsActive = currentProfile != nil && (uid == "Merge" || uid == "Script" || activeCompanionUIDs.contains(uid))
            if affectsActive {
                let ok = await applyConfiguration()
                if isReloadingAfterRestore { return false }
                if !ok { return false }
            }
            if (uid == "Merge" || uid == "Script"), verge.autoBackupOnChange, !isReloadingAfterRestore, !isShuttingDown {
                await createLocalBackup(showToast: false)
            }
            return true
        } catch {
            showError(error)
            return false
        }
    }

    func companionUID(profileUID: String, kind: ProfileCompanionKind) async -> String? {
        if rejectIfConfigLoadFailed() { return nil }
        return (try? await profileService.companion(for: profileUID, kind: kind))?.uid
    }

    func globalCompanionUID(_ kind: ProfileCompanionKind) async -> String {
        if rejectIfConfigLoadFailed() { return "" }
        return ((try? await profileService.globalCompanion(kind))?.uid) ?? (kind == .merge ? "Merge" : "Script")
    }

    func fileURL(uid: String) async -> URL? {
        await profileService.fileURL(uid: uid)
    }

    func readRuntimeConfigText() -> String {
        (try? String(contentsOf: paths.runtimeConfigFile, encoding: .utf8)) ?? ""
    }

    func copySubscriptionURL(_ item: ProfileItem) {
        guard let url = item.url, !url.isEmpty else { return }
        copyToClipboard(url, toast: Localization.shared.t("native.profiles.copyUrlSuccess"))
    }

    func revealProfileFile(uid: String) async {
        if let url = await profileService.fileURL(uid: uid) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    // MARK: Scheduler helpers

    func runScheduledProfileUpdates() async {
        guard !hasConfigLoadFailure, !isReloadingAfterRestore, !backupBusy, !isShuttingDown else { return }
        let due = await profileService.profilesDueForUpdate()
        guard !due.isEmpty else { return }
        var currentUpdated = false
        for item in due where !updatingProfileUIDs.contains(item.uid) {
            updatingProfileUIDs.insert(item.uid)
            let localProxy: (host: String, port: Int)? = (item.option?.selfProxy == true && isCoreRunning) ? ("127.0.0.1", clash.mixedPort) : nil
            do {
                _ = try await profileService.updateRemote(uid: item.uid, localProxy: localProxy)
                appendLog(level: "info", category: "Profile", message: "Auto-updated \(item.name)")
                if item.uid == profiles.current { currentUpdated = true }
            } catch {
                appendLog(level: "warning", category: "Profile", message: "Auto-update failed for \(item.name): \(error.localizedDescription)")
            }
            updatingProfileUIDs.remove(item.uid)
        }
        profiles = await profileService.snapshot()
        if currentUpdated { _ = await applyConfiguration() }
    }

    func runScheduledBackupIfNeeded() async {
        guard verge.enableAutoBackupSchedule, !backupBusy, !isShuttingDown else { return }
        let hours = min(max(1, verge.autoBackupIntervalHours), 24 * 365)
        let interval = TimeInterval(hours) * 3600
        let paths = self.paths
        let doBackup: Bool = await Task.detached(priority: .utility) {
            let service = BackupService(paths: paths)
            guard let latest = service.listLocalBackups().first?.date else { return true }
            return Date().timeIntervalSince(latest) >= interval
        }.value
        guard doBackup else { return }
        backupBusy = true
        defer { backupBusy = false }
        do {
            let paths = self.paths
            let record = try await Task.detached(priority: .utility) {
                try BackupService(paths: paths).createLocalBackup()
            }.value
            localBackups = backupService.listLocalBackups()
            appendLog(level: "info", category: "Backup", message: "Scheduled backup created: \(record.filename)")
        } catch {
            appendLog(level: "warning", category: "Backup", message: "Scheduled backup failed: \(error.localizedDescription)")
        }
    }
}

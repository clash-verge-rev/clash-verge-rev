import Foundation

public enum ProfileServiceError: Error, LocalizedError, Equatable {
    case notFound(String)
    case invalidURL
    case invalidYAML(String)
    case scriptError(String)
    case missingFile(String)
    case missingCompanion(String)
    case restoreInProgress

    public var errorDescription: String? {
        switch self {
        case .notFound(let uid): return "Profile not found: \(uid)"
        case .invalidURL: return "Invalid profile URL. Please enter a URL starting with http:// or https://"
        case .invalidYAML(let message): return "YAML error: \(message)"
        case .scriptError(let message): return message
        case .missingFile(let uid): return "Profile file is missing for \(uid)"
        case .missingCompanion(let kind): return "Missing profile companion: \(kind)"
        case .restoreInProgress: return "A backup restore is in progress"
        }
    }
}

/// Serialises access to `profiles.yaml`, profile files, and subscription refreshes.
public actor ProfileService {
    public nonisolated let paths: AppPaths
    private let store: ConfigStore
    private let fetcher: SubscriptionFetcher
    private var currentIndex: ProfileIndex
    /// Set while a backup restore is replacing files. Actor methods that are already
    /// suspended at a network/validation await re-check this before writing anything.
    private var restoreMode = false

    public init(store: ConfigStore, fetcher: SubscriptionFetcher = SubscriptionFetcher()) {
        self.store = store
        self.paths = store.paths
        self.fetcher = fetcher
        self.currentIndex = store.loadProfiles()
    }

    /// Barrier: returns after every earlier synchronous actor operation has finished.
    /// Suspended operations observe `restoreMode` when they resume and abort writes.
    public func enterRestoreMode() {
        restoreMode = true
    }

    public func exitRestoreMode() {
        restoreMode = false
    }

    private func ensureWritable() throws {
        if restoreMode { throw ProfileServiceError.restoreInProgress }
    }

    public func snapshot() -> ProfileIndex {
        currentIndex
    }

    public func reload() -> ProfileIndex {
        currentIndex = store.loadProfiles()
        return currentIndex
    }

    // MARK: Import and create

    public func importRemote(
        urlString: String,
        name: String? = nil,
        desc: String? = nil,
        option: ProfileOption? = nil,
        localProxy: (host: String, port: Int)? = nil
    ) async throws -> ProfileItem {
        try ensureWritable()
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
            throw ProfileServiceError.invalidURL
        }
        let result = try await fetcher.fetch(urlString: trimmed, option: option, localProxy: localProxy)
        try ensureWritable()
        try validateConfigYAML(result.body)

        var companions: [ProfileItem] = []
        for kind in ProfileCompanionKind.allCases {
            companions.append(try store.makeCompanion(kind))
        }
        let uid = ConfigStore.shortUID(prefix: "R")
        let file = "\(uid).yaml"
        try store.writeProfileFile(file, contents: result.body)

        var resolvedOption = option ?? ProfileOption()
        resolvedOption.merge = companions.first { $0.type == .merge }?.uid
        resolvedOption.script = companions.first { $0.type == .script }?.uid
        resolvedOption.rules = companions.first { $0.type == .rules }?.uid
        resolvedOption.proxies = companions.first { $0.type == .proxies }?.uid
        resolvedOption.groups = companions.first { $0.type == .groups }?.uid
        if resolvedOption.timeoutSeconds == nil { resolvedOption.timeoutSeconds = 20 }
        if resolvedOption.allowAutoUpdate == nil { resolvedOption.allowAutoUpdate = true }
        if resolvedOption.updateInterval == nil { resolvedOption.updateInterval = result.updateIntervalMinutes.map { min($0, ProfileUpdateLimits.maxIntervalMinutes) } }
        if let value = resolvedOption.updateInterval { resolvedOption.updateInterval = min(max(0, value), ProfileUpdateLimits.maxIntervalMinutes) }

        var item = ProfileItem(uid: uid, type: .remote, name: name?.isEmpty == false ? name! : (result.suggestedName ?? "Remote File"))
        item.file = file
        item.desc = desc
        item.url = trimmed
        item.extra = result.extra
        item.home = result.home
        item.updated = Int(Date().timeIntervalSince1970)
        item.option = resolvedOption

        currentIndex.items.append(contentsOf: companions)
        currentIndex.items.append(item)
        if currentIndex.current == nil { currentIndex.current = uid }
        try store.saveProfiles(currentIndex)
        return item
    }

    public func createLocal(name: String, contents: String? = nil, option: ProfileOption? = nil) throws -> ProfileItem {
        try ensureWritable()
        let body = contents ?? ClashDefaults.itemLocalTemplate
        try validateConfigYAML(body)
        let companions = try ProfileCompanionKind.allCases.map { try store.makeCompanion($0) }
        let uid = ConfigStore.shortUID(prefix: "L")
        let file = "\(uid).yaml"
        try store.writeProfileFile(file, contents: body)
        var resolvedOption = option ?? ProfileOption()
        resolvedOption.merge = companions.first { $0.type == .merge }?.uid
        resolvedOption.script = companions.first { $0.type == .script }?.uid
        resolvedOption.rules = companions.first { $0.type == .rules }?.uid
        resolvedOption.proxies = companions.first { $0.type == .proxies }?.uid
        resolvedOption.groups = companions.first { $0.type == .groups }?.uid
        var item = ProfileItem(uid: uid, type: .local, name: name.isEmpty ? "Local File" : name)
        item.file = file
        item.desc = option == nil ? nil : ""
        item.updated = Int(Date().timeIntervalSince1970)
        item.option = resolvedOption
        currentIndex.items.append(contentsOf: companions)
        currentIndex.items.append(item)
        if currentIndex.current == nil { currentIndex.current = uid }
        try store.saveProfiles(currentIndex)
        return item
    }

    public func importLocal(fileURL: URL, name: String? = nil, option: ProfileOption? = nil) throws -> ProfileItem {
        try ensureWritable()
        let source = fileURL.standardizedFileURL
        guard source.pathExtension.lowercased() == "yaml" || source.pathExtension.lowercased() == "yml" else {
            throw ProfileServiceError.invalidYAML("Only YAML Files Supported")
        }
        let body = try String(contentsOf: source, encoding: .utf8)
        let displayName = name?.isEmpty == false ? name! : source.deletingPathExtension().lastPathComponent
        return try createLocal(name: displayName, contents: body, option: option)
    }

    // MARK: Update

    public func updateRemote(uid: String, localProxy: (host: String, port: Int)? = nil) async throws -> ProfileItem {
        try ensureWritable()
        guard let index = currentIndex.items.firstIndex(where: { $0.uid == uid }) else {
            throw ProfileServiceError.notFound(uid)
        }
        let item = currentIndex.items[index]
        guard item.type == .remote, let url = item.url, !url.isEmpty else {
            throw ProfileServiceError.invalidURL
        }
        let result = try await fetcher.fetch(urlString: url, option: item.option, localProxy: localProxy)
        try ensureWritable()
        try validateConfigYAML(result.body)
        guard let updatedIndex = currentIndex.items.firstIndex(where: { $0.uid == uid }) else {
            throw ProfileServiceError.notFound(uid)
        }
        var updated = currentIndex.items[updatedIndex]
        let file = updated.file ?? "\(uid).yaml"
        updated.file = file
        try store.writeProfileFile(file, contents: result.body)
        updated.extra = result.extra ?? updated.extra
        updated.home = result.home ?? updated.home
        updated.updated = Int(Date().timeIntervalSince1970)
        if updated.option == nil { updated.option = ProfileOption() }
        if updated.option?.updateInterval == nil { updated.option?.updateInterval = result.updateIntervalMinutes.map { min($0, ProfileUpdateLimits.maxIntervalMinutes) } }
        if updated.option?.timeoutSeconds == nil { updated.option?.timeoutSeconds = 20 }
        if updated.option?.allowAutoUpdate == nil { updated.option?.allowAutoUpdate = true }
        currentIndex.items[updatedIndex] = updated
        try store.saveProfiles(currentIndex)
        return updated
    }

    public func updateAll(localProxy: (host: String, port: Int)? = nil) async -> [String: Result<ProfileItem, Error>] {
        if restoreMode { return [:] }
        var results: [String: Result<ProfileItem, Error>] = [:]
        for item in currentIndex.items where item.type == .remote {
            do {
                let updated = try await updateRemote(uid: item.uid, localProxy: localProxy)
                results[item.uid] = .success(updated)
            } catch {
                results[item.uid] = .failure(error)
            }
        }
        return results
    }

    // MARK: Selection and metadata

    @discardableResult
    public func setCurrent(uid: String) throws -> ProfileIndex {
        try ensureWritable()
        guard let item = currentIndex.item(uid: uid), item.isUserProfile else {
            throw ProfileServiceError.notFound(uid)
        }
        var next = currentIndex
        next.current = uid
        try store.saveProfiles(next)
        currentIndex = next
        return next
    }

    @discardableResult
    public func patch(uid: String, name: String? = nil, desc: String? = nil, url: String? = nil, option: ProfileOption? = nil) throws -> ProfileItem {
        try ensureWritable()
        guard let index = currentIndex.items.firstIndex(where: { $0.uid == uid }) else {
            throw ProfileServiceError.notFound(uid)
        }
        var next = currentIndex
        if let name { next.items[index].name = name }
        if let desc { next.items[index].desc = desc }
        if let url {
            if next.items[index].type == .remote {
                let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let parsed = URL(string: trimmed), let scheme = parsed.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
                    throw ProfileServiceError.invalidURL
                }
                next.items[index].url = trimmed
            }
        }
        if let option {
            var merged = next.items[index].option ?? ProfileOption()
            if option.userAgent != nil { merged.userAgent = option.userAgent }
            if option.withProxy != nil { merged.withProxy = option.withProxy }
            if option.selfProxy != nil { merged.selfProxy = option.selfProxy }
            if let value = option.updateInterval { merged.updateInterval = min(max(0, value), ProfileUpdateLimits.maxIntervalMinutes) }
            if option.timeoutSeconds != nil { merged.timeoutSeconds = option.timeoutSeconds }
            if option.acceptInvalidCerts != nil { merged.acceptInvalidCerts = option.acceptInvalidCerts }
            if option.allowAutoUpdate != nil { merged.allowAutoUpdate = option.allowAutoUpdate }
            merged.merge = merged.merge ?? option.merge
            merged.script = merged.script ?? option.script
            merged.rules = merged.rules ?? option.rules
            merged.proxies = merged.proxies ?? option.proxies
            merged.groups = merged.groups ?? option.groups
            next.items[index].option = merged
        }
        try store.saveProfiles(next)
        currentIndex = next
        return next.items[index]
    }

    @discardableResult
    public func delete(uid: String) throws -> ProfileIndex {
        try ensureWritable()
        guard let index = currentIndex.items.firstIndex(where: { $0.uid == uid }) else {
            throw ProfileServiceError.notFound(uid)
        }
        let item = currentIndex.items[index]
        guard item.isUserProfile else { throw ProfileServiceError.notFound(uid) }
        var companionUIDs: [String] = []
        if let option = item.option {
            for kind in ProfileCompanionKind.allCases {
                if let value = option.companionUID(kind), !value.isEmpty { companionUIDs.append(value) }
            }
        }
        var files: [String] = []
        if let file = item.file { files.append(file) }
        for companionUID in companionUIDs {
            if let companion = currentIndex.item(uid: companionUID), let file = companion.file {
                files.append(file)
            }
        }
        var next = currentIndex
        next.items.removeAll { $0.uid == uid || companionUIDs.contains($0.uid) }
        if next.current == uid {
            next.current = next.items.first(where: \.isUserProfile)?.uid
        }
        try store.saveProfiles(next)
        currentIndex = next
        for file in files { store.deleteProfileFile(file) }
        return next
    }

    @discardableResult
    public func reorder(uid: String, before targetUID: String) throws -> ProfileIndex {
        try ensureWritable()
        guard let from = currentIndex.items.firstIndex(where: { $0.uid == uid }),
              let target = currentIndex.items.firstIndex(where: { $0.uid == targetUID }) else {
            return currentIndex
        }
        let item = currentIndex.items.remove(at: from)
        let insertion = from < target ? target - 1 : target
        currentIndex.items.insert(item, at: min(max(0, insertion), currentIndex.items.count))
        try store.saveProfiles(currentIndex)
        return currentIndex
    }

    @discardableResult
    public func move(uid: String, toUserIndex target: Int) throws -> ProfileIndex {
        try ensureWritable()
        var users = currentIndex.items.filter(\.isUserProfile)
        guard let currentPosition = users.firstIndex(where: { $0.uid == uid }) else {
            throw ProfileServiceError.notFound(uid)
        }
        let clamped = min(max(0, target), users.count - 1)
        guard clamped != currentPosition else { return currentIndex }
        let item = users.remove(at: currentPosition)
        users.insert(item, at: clamped)
        let companions = currentIndex.items.filter { !$0.isUserProfile }
        currentIndex.items = companions + users
        try store.saveProfiles(currentIndex)
        return currentIndex
    }

    // MARK: Companions and files

    public func ensureCompanions(for profileUID: String) throws -> ProfileItem {
        try ensureWritable()
        guard let index = currentIndex.items.firstIndex(where: { $0.uid == profileUID }) else {
            throw ProfileServiceError.notFound(profileUID)
        }
        var item = currentIndex.items[index]
        var option = item.option ?? ProfileOption()
        var newItems: [ProfileItem] = []
        var changed = false
        for kind in ProfileCompanionKind.allCases {
            let existingUID = option.companionUID(kind)
            if existingUID == nil || currentIndex.item(uid: existingUID ?? "") == nil {
                let companion = try store.makeCompanion(kind)
                newItems.append(companion)
                switch kind {
                case .merge: option.merge = companion.uid
                case .script: option.script = companion.uid
                case .rules: option.rules = companion.uid
                case .proxies: option.proxies = companion.uid
                case .groups: option.groups = companion.uid
                }
                changed = true
            }
        }
        if changed {
            item.option = option
            currentIndex.items[index] = item
            currentIndex.items.append(contentsOf: newItems)
            try store.saveProfiles(currentIndex)
        }
        return item
    }

    public func companion(for profileUID: String, kind: ProfileCompanionKind) throws -> ProfileItem {
        try ensureWritable()
        guard let profile = currentIndex.item(uid: profileUID) else { throw ProfileServiceError.notFound(profileUID) }
        if let uid = profile.option?.companionUID(kind), let existing = currentIndex.item(uid: uid) {
            return existing
        }
        let ensured = try ensureCompanions(for: profileUID)
        guard let uid = ensured.option?.companionUID(kind), let companion = currentIndex.item(uid: uid) else {
            throw ProfileServiceError.missingCompanion(kind.rawValue)
        }
        return companion
    }

    public func globalCompanion(_ kind: ProfileCompanionKind) throws -> ProfileItem {
        try ensureWritable()
        let uid = kind == .merge ? "Merge" : "Script"
        if let existing = currentIndex.item(uid: uid) { return existing }
        let companion = try store.makeGlobalCompanion(kind)
        currentIndex.items.insert(companion, at: 0)
        try store.saveProfiles(currentIndex)
        return companion
    }

    public func readFile(uid: String) throws -> String {
        guard let item = currentIndex.item(uid: uid), let file = item.file else {
            throw ProfileServiceError.missingFile(uid)
        }
        do {
            return try store.readProfileFile(file)
        } catch {
            throw ProfileServiceError.missingFile(uid)
        }
    }

    public func saveFile(uid: String, contents: String) throws {
        try ensureWritable()
        guard let index = currentIndex.items.firstIndex(where: { $0.uid == uid }),
              currentIndex.items[index].isUserProfile,
              let file = currentIndex.items[index].file else {
            throw ProfileServiceError.missingFile(uid)
        }
        guard let parsed = try? YAMLValue.parse(contents), parsed.objectValue != nil else {
            throw ProfileServiceError.invalidYAML("Profile must be a YAML mapping")
        }
        try store.writeProfileFile(file, contents: contents)
        currentIndex.items[index].updated = Int(Date().timeIntervalSince1970)
        try store.saveProfiles(currentIndex)
    }

    public func rawFile(uid: String) throws -> String {
        guard let item = currentIndex.item(uid: uid), let file = item.file else {
            throw ProfileServiceError.missingFile(uid)
        }
        return (try? store.readProfileFile(file)) ?? ""
    }

    public func fileURL(uid: String) -> URL? {
        guard let file = currentIndex.item(uid: uid)?.file else { return nil }
        return store.safeProfileURL(named: file)
    }

    public func saveRawFile(uid: String, contents: String) throws {
        try ensureWritable()
        guard let index = currentIndex.items.firstIndex(where: { $0.uid == uid }), let file = currentIndex.items[index].file else {
            throw ProfileServiceError.missingFile(uid)
        }
        let type = currentIndex.items[index].type
        switch type {
        case .script:
            do {
                let hasMain = try ConfigRenderer.validateScript(contents)
                guard hasMain else {
                    throw ProfileServiceError.scriptError("Script error: main function not found")
                }
            } catch let error as ProfileServiceError {
                throw error
            } catch {
                throw ProfileServiceError.scriptError(error.localizedDescription)
            }
        case .merge, .rules, .proxies, .groups:
            if !contents.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let parsed = try? YAMLValue.parse(contents), parsed.objectValue != nil {
                // valid mapping
            } else if !contents.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if type == .merge {
                    throw ProfileServiceError.invalidYAML("Merge file must be a YAML mapping")
                }
                // Sequence override files may be empty or contain only comments.
                let meaningful = contents.split(separator: "\n").contains { line in
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    return !trimmed.isEmpty && !trimmed.hasPrefix("#")
                }
                if meaningful { throw ProfileServiceError.invalidYAML("Override file must be a YAML mapping") }
            }
        case .remote, .local:
            guard let parsed = try? YAMLValue.parse(contents), parsed.objectValue != nil else {
                throw ProfileServiceError.invalidYAML("Profile must be a YAML mapping")
            }
        }
        try store.writeProfileFile(file, contents: contents)
        currentIndex.items[index].updated = Int(Date().timeIntervalSince1970)
        try store.saveProfiles(currentIndex)
    }

    @discardableResult
    public func recordSelection(uid: String, group: String, node: String) throws -> ProfileIndex {
        try ensureWritable()
        guard let index = currentIndex.items.firstIndex(where: { $0.uid == uid }) else {
            return currentIndex
        }
        currentIndex.items[index].selected[group] = node
        try store.saveProfiles(currentIndex)
        return currentIndex
    }

    public func nextUpdateDate(for item: ProfileItem) -> Date? {
        guard item.type == .remote,
              item.option?.allowAutoUpdate ?? true,
              let interval = item.option?.updateInterval, interval > 0,
              let updated = item.updated else { return nil }
        let clamped = min(interval, ProfileUpdateLimits.maxIntervalMinutes)
        return Date(timeIntervalSince1970: TimeInterval(updated) + TimeInterval(clamped) * 60)
    }

    public func profilesDueForUpdate(now: Date = Date()) -> [ProfileItem] {
        currentIndex.items.filter { item in
            guard let next = nextUpdateDate(for: item) else { return false }
            return next <= now
        }
    }

    private func validateConfigYAML(_ body: String) throws {
        guard let parsed = try? YAMLValue.parse(body), let object = parsed.objectValue else {
            throw ProfileServiceError.invalidYAML("Subscription did not return a YAML mapping")
        }
        let hasProxyMaterial = object["proxies"] != nil || object["proxy-providers"] != nil
        let hasRules = object["rules"] != nil || object["rule-providers"] != nil
        if !hasProxyMaterial && !hasRules {
            throw ProfileServiceError.invalidYAML("Subscription contains neither proxies nor rules")
        }
    }
}

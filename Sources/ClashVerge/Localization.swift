import Foundation
import SwiftUI

/// Loads the JSON translation catalogues that ship inside the app bundle.
@MainActor
public final class Localization: ObservableObject {
    public static let shared = Localization()

    public struct Language: Identifiable, Equatable, Sendable {
        public let code: String
        public let label: String
        public var id: String { code }
    }

    public static let supportedLanguages: [Language] = [
        .init(code: "en", label: "English"),
        .init(code: "zh", label: "简体中文"),
        .init(code: "zhtw", label: "繁體中文"),
        .init(code: "jp", label: "日本語"),
        .init(code: "ko", label: "한국어"),
        .init(code: "de", label: "Deutsch"),
        .init(code: "es", label: "Español"),
        .init(code: "pt", label: "Português"),
        .init(code: "ru", label: "Русский"),
        .init(code: "fa", label: "فارسی"),
        .init(code: "ar", label: "العربية"),
        .init(code: "tr", label: "Türkçe"),
        .init(code: "id", label: "Bahasa Indonesia"),
        .init(code: "vi", label: "Tiếng Việt"),
        .init(code: "tt", label: "Татар"),
    ]

    @Published public private(set) var language: String = "en"
    /// Flattened `"page.title"` -> text tables per `"language/file"`.
    private var cache: [String: [String: String]] = [:]

    private init() {}

    public static var systemLanguage: String {
        let preferred = Locale.preferredLanguages.first ?? "en"
        return normalize(preferred)
    }

    public static func normalize(_ code: String) -> String {
        let lower = code.lowercased().replacingOccurrences(of: "_", with: "-")
        if lower.hasPrefix("zh-hant") || lower.hasPrefix("zh-tw") || lower.hasPrefix("zh-hk") || lower == "zhtw" { return "zhtw" }
        if lower.hasPrefix("zh") { return "zh" }
        if lower.hasPrefix("ja") || lower == "jp" { return "jp" }
        let base = lower.split(separator: "-").first.map(String.init) ?? lower
        return supportedLanguages.contains { $0.code == base } ? base : "en"
    }

    public func setLanguage(_ code: String) {
        let normalized = Self.normalize(code)
        guard normalized != language || cache.isEmpty else { return }
        language = normalized
    }

    public func t(_ key: String, _ replacements: [String: String] = [:]) -> String {
        var value = lookup(key, language: language)
        if value == nil, language != "en" { value = lookup(key, language: "en") }
        guard var result = value else { return key.split(separator: ".").last.map(String.init) ?? key }
        for (name, replacement) in replacements {
            result = result.replacingOccurrences(of: "{{\(name)}}", with: replacement)
        }
        return result
    }

    private func lookup(_ key: String, language: String) -> String? {
        let parts = key.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let file = String(parts[0])
        let flatKey = String(parts[1])
        return load(file: file, language: language)[flatKey]
    }

    private func load(file: String, language: String) -> [String: String] {
        let cacheKey = "\(language)/\(file)"
        if let cached = cache[cacheKey] { return cached }
        let resources = AppResources.bundle
        let url = resources.url(forResource: file, withExtension: "json", subdirectory: "locales/\(language)")
            ?? resources.url(forResource: file, withExtension: "json", subdirectory: "locales/en")
        guard let url, let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            cache[cacheKey] = [:]
            return [:]
        }
        var flat: [String: String] = [:]
        flatten(object, prefix: "", into: &flat)
        cache[cacheKey] = flat
        return flat
    }

    private func flatten(_ object: [String: Any], prefix: String, into result: inout [String: String]) {
        for (key, value) in object {
            let path = prefix.isEmpty ? key : "\(prefix).\(key)"
            if let text = value as? String {
                result[path] = text
            } else if let nested = value as? [String: Any] {
                flatten(nested, prefix: path, into: &result)
            }
        }
    }
}

private struct LocalizationEnvironmentKey: EnvironmentKey {
    static let defaultValue: Localization? = nil
}

public extension EnvironmentValues {
    var l10n: Localization? {
        get { self[LocalizationEnvironmentKey.self] }
        set { self[LocalizationEnvironmentKey.self] = newValue }
    }
}

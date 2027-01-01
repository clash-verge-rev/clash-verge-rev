import Foundation

/// Parses `clash://install-config?...` and `clash-verge://install-config?...` links.
///
/// Subscription URLs routinely contain `&` and percent-encoded query parameters of their
/// own, so the outer query is parsed from the raw link and the target is percent-decoded
/// only until it becomes a valid HTTP(S) URL (one round for normal links, two or three for
/// encoded/double-encoded links).
public enum DeepLinkParser {
    public struct Result: Equatable, Sendable {
        public let subscriptionURL: String
        public let name: String?

        public init(subscriptionURL: String, name: String?) {
            self.subscriptionURL = subscriptionURL
            self.name = name
        }
    }

    public static func parse(_ url: URL) -> Result? {
        let scheme = url.scheme?.lowercased() ?? ""
        guard scheme == "clash" || scheme == "clash-verge" else { return nil }
        let absolute = url.absoluteString
        guard let question = absolute.firstIndex(of: "?") else { return nil }
        let rawQuery = String(absolute[absolute.index(after: question)...])
        let lowerQuery = rawQuery.lowercased()

        // Match the outer `url=` parameter only at the start of the query or after `&`.
        let valueStart: String.Index
        let parameterStart: String.Index
        if lowerQuery.hasPrefix("url=") {
            valueStart = rawQuery.index(rawQuery.startIndex, offsetBy: 4)
            parameterStart = rawQuery.startIndex
        } else if let found = rawQuery.range(of: "&url=", options: [.caseInsensitive]) {
            valueStart = found.upperBound
            parameterStart = rawQuery.index(after: found.lowerBound) // skip '&'
        } else {
            return nil
        }

        let prefix = String(rawQuery[..<parameterStart])
        let prefixName = nameParameter(in: prefix)
        var targetRaw = String(rawQuery[valueStart...])
        var trailingName: String?

        let startsWithLiteralScheme = targetRaw.lowercased().hasPrefix("http://") || targetRaw.lowercased().hasPrefix("https://")
        if !startsWithLiteralScheme, let separator = targetRaw.range(of: "&name=", options: [.caseInsensitive]) {
            // Only treat `&name=` as part of the outer link when removing it yields a
            // decodable subscription URL; otherwise it belongs to the subscription itself.
            let candidate = String(targetRaw[..<separator.lowerBound])
            if decodeUntilValidURL(candidate) != nil {
                trailingName = String(targetRaw[separator.upperBound...])
                targetRaw = candidate
            }
        }

        guard let subscription = decodeUntilValidURL(targetRaw) else { return nil }
        let rawName = prefixName ?? trailingName
        let name = rawName.flatMap { value -> String? in
            let decoded = (value.removingPercentEncoding ?? value).trimmingCharacters(in: .whitespacesAndNewlines)
            return decoded.isEmpty ? nil : decoded
        }
        return Result(subscriptionURL: subscription, name: name)
    }

    private static func nameParameter(in prefix: String) -> String? {
        let trimmed = prefix.hasSuffix("&") ? String(prefix.dropLast()) : prefix
        guard !trimmed.isEmpty else { return nil }
        for part in trimmed.split(separator: "&", omittingEmptySubsequences: true) {
            let item = String(part)
            if item.lowercased().hasPrefix("name=") {
                return String(item.dropFirst("name=".count))
            }
        }
        return nil
    }

    /// Decodes just enough times to obtain a valid HTTP(S) URL, preserving percent-escapes
    /// that are part of the subscription's own query string.
    private static func decodeUntilValidURL(_ raw: String) -> String? {
        var candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for _ in 0...3 {
            if isValidHTTPURL(candidate) { return candidate }
            guard let decoded = candidate.removingPercentEncoding, decoded != candidate else { break }
            candidate = decoded
        }
        return nil
    }

    private static func isValidHTTPURL(_ string: String) -> Bool {
        guard let url = URL(string: string),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return false }
        return true
    }
}

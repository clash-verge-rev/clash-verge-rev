import Foundation

public struct DiagnosticsSnapshot: Sendable {
    public let text: String

    public init(text: String) {
        self.text = text
    }
}

/// Builds and exports a redacted diagnostics report for troubleshooting.
public final class DiagnosticsService: @unchecked Sendable {
    public static let shared = DiagnosticsService()

    private let paths: AppPaths
    private let desktopDirectory: URL?

    /// - Parameters:
    ///   - paths: Data directory to inspect.
    ///   - desktopDirectory: Override for the export destination (defaults to `~/Desktop`).
    public init(paths: AppPaths = .standard, desktopDirectory: URL? = nil) {
        self.paths = paths
        self.desktopDirectory = desktopDirectory
    }

    public func snapshot(
        coreVersion: String?,
        corePath: String?,
        coreState: String,
        profileCount: Int,
        runningMode: String
    ) -> DiagnosticsSnapshot {
        DiagnosticsSnapshot(
            text: makeReport(
                coreVersion: coreVersion,
                corePath: corePath,
                coreState: coreState,
                profileCount: profileCount,
                runningMode: runningMode
            )
        )
    }

    public func makeReport(
        coreVersion: String?,
        corePath: String?,
        coreState: String,
        profileCount: Int,
        runningMode: String
    ) -> String {
        let system = NetworkInfoService.systemInformation()
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]

        var lines: [String] = []
        lines.append("Clash Verge Diagnostics Report")
        lines.append("==============================")
        lines.append("Generated: \(formatter.string(from: Date()))")
        lines.append("App Version: \(system.appVersion)")
        lines.append("Operating System: \(system.osVersion) (\(system.architecture))")
        lines.append("Hostname: \(system.hostname)")
        lines.append("")
        lines.append("Core Version: \(nonEmpty(coreVersion) ?? "unknown")")
        lines.append("Core Path: \(nonEmpty(corePath) ?? "not found")")
        lines.append("Core State: \(coreState)")
        lines.append("Running Mode: \(runningMode)")
        lines.append("Data Directory: \(paths.home.path)")
        lines.append("Profile Count: \(profileCount)")
        lines.append("")
        lines.append("Data Files:")
        lines.append(contentsOf: dataFileLines())
        lines.append("")
        lines.append("Recent App Log (last 80 lines):")
        lines.append(contentsOf: logTail(maxLines: 80))
        return Self.redact(lines.joined(separator: "\n")) + "\n"
    }

    /// Writes the report to a timestamped text file on the Desktop (falling back to the temp directory).
    public func exportReport(_ report: String) throws -> URL {
        let fileManager = FileManager.default
        let filename = "clash-verge-diagnostics-\(Self.fileTimestamp(Date())).txt"
        guard let data = report.data(using: .utf8) else {
            throw AppError("Unable to encode diagnostics report as UTF-8.")
        }

        let desktop = desktopDirectory
            ?? fileManager.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)

        var candidates: [URL] = []
        if desktopDirectory != nil {
            try? fileManager.createDirectory(at: desktop, withIntermediateDirectories: true)
        }
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: desktop.path, isDirectory: &isDirectory), isDirectory.boolValue {
            candidates.append(desktop)
        }
        candidates.append(fileManager.temporaryDirectory)

        var lastError: Error?
        for directory in candidates {
            do {
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
                let url = Self.uniqueURL(in: directory, filename: filename, fileManager: fileManager)
                try data.write(to: url, options: .atomic)
                return url
            } catch {
                lastError = error
            }
        }
        throw AppError("Unable to export diagnostics report: \(lastError?.localizedDescription ?? "unknown error")")
    }

    // MARK: - Report sections

    private func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func dataFileLines() -> [String] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: paths.home, includingPropertiesForKeys: nil, options: []) else {
            return ["  (data directory not readable)"]
        }
        let sorted = items.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        var lines: [String] = []
        for item in sorted {
            let name = item.lastPathComponent
            var isDirectory: ObjCBool = false
            let exists = fm.fileExists(atPath: item.path, isDirectory: &isDirectory)
            if exists && isDirectory.boolValue {
                let childCount = (try? fm.contentsOfDirectory(atPath: item.path).count) ?? 0
                let size = Self.directorySize(item)
                lines.append("  \(name)/ — \(childCount) items, \(Self.formatBytes(size))")
                if name == "profiles" {
                    let children = (try? fm.contentsOfDirectory(
                        at: item,
                        includingPropertiesForKeys: nil,
                        options: [.skipsHiddenFiles]
                    )) ?? []
                    for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                        let attrs = try? fm.attributesOfItem(atPath: child.path)
                        let childSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                        lines.append("    profiles/\(child.lastPathComponent) — \(Self.formatBytes(childSize))")
                    }
                }
            } else {
                let attrs = try? fm.attributesOfItem(atPath: item.path)
                let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                lines.append("  \(name) — \(Self.formatBytes(size))")
            }
        }
        return lines.isEmpty ? ["  (no data files)"] : lines
    }

    private func logTail(maxLines: Int) -> [String] {
        let fm = FileManager.default
        var candidates: [URL] = [paths.latestLogFile]
        if let logs = try? fm.contentsOfDirectory(
            at: paths.logsDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            let others = logs
                .filter { $0.pathExtension.lowercased() == "log" && $0.lastPathComponent != "latest.log" }
                .sorted { lhs, rhs in
                    let l = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                    let r = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                    return l > r
                }
            candidates.append(contentsOf: others)
        }

        for url in candidates {
            guard let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty else { continue }
            var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            if lines.last == "" { lines.removeLast() }
            let tail = lines.suffix(maxLines)
            if !tail.isEmpty {
                return tail.map { "  \($0)" }
            }
        }
        return ["  (no application log available)"]
    }

    private static func directorySize(_ url: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: []) else {
            return 0
        }
        var total: Int64 = 0
        for case let item as URL in enumerator {
            let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            if values?.isRegularFile == true {
                total += Int64(values?.fileSize ?? 0)
            }
        }
        return total
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
        return formatter.string(fromByteCount: bytes)
    }

    private static func fileTimestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return formatter.string(from: date)
    }

    private static func uniqueURL(in directory: URL, filename: String, fileManager: FileManager) -> URL {
        var candidate = directory.appendingPathComponent(filename)
        guard fileManager.fileExists(atPath: candidate.path) else { return candidate }
        let base = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension
        var index = 2
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(base)-\(index).\(ext)")
            index += 1
        }
        return candidate
    }

    // MARK: - Redaction

    private static let sensitiveKeyRegex = try! NSRegularExpression(
        pattern: "(?i)([\"']?[A-Za-z0-9_.-]*(?:secret|password|passwd|token|api[_-]?key|authorization|private[-_]?key|uuid|cookie|credential|session)[A-Za-z0-9_.-]*[\"']?\\s*[:=])",
        options: []
    )

    private static let credentialURLRegex = try! NSRegularExpression(
        pattern: "://[^/@\\s]+@",
        options: []
    )

    /// Removes secret/password/token values from log lines and YAML snippets.
    public static func redact(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { redactLine(String($0)) }
            .joined(separator: "\n")
    }

    static func redactLine(_ line: String) -> String {
        var result = line
        let nsLine = result as NSString
        let fullRange = NSRange(location: 0, length: nsLine.length)

        if let match = sensitiveKeyRegex.firstMatch(in: result, options: [], range: fullRange),
           let keyRange = Range(match.range(at: 1), in: result) {
            let prefix = String(result[..<keyRange.upperBound])
            result = prefix + " [REDACTED]"
        } else {
            let lower = result.lowercased()
            if lower.contains("secret:") || lower.contains("secret=")
                || lower.contains("password") || lower.contains("passwd") {
                let leading = result.prefix { $0 == " " || $0 == "\t" }
                result = String(leading) + "[REDACTED]"
            }
        }

        let nsResult = result as NSString
        result = credentialURLRegex.stringByReplacingMatches(
            in: result,
            options: [],
            range: NSRange(location: 0, length: nsResult.length),
            withTemplate: "://[REDACTED]@"
        )
        return result
    }
}

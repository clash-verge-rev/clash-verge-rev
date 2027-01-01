import Foundation

/// Every location the native app reads or writes.
///
/// The layout intentionally matches the previous Clash Verge data directory on macOS
/// (`~/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev`), so an
/// existing installation keeps its profiles, settings, and core binaries.
public struct AppPaths: Sendable, Equatable {
    public static let releaseBundleID = "io.github.clash-verge-rev.clash-verge-rev"
    public static let developmentBundleID = "io.github.clash-verge-rev.clash-verge-rev.dev"

    public let home: URL
    public let isDevelopment: Bool

    public init(home: URL? = nil, isDevelopment: Bool? = nil) {
        let env = ProcessInfo.processInfo.environment
        let runningInAppBundle = Bundle.main.bundleURL.pathExtension == "app"
        // `swift run` / `make run` execute a bare binary, so they use the isolated `.dev`
        // data directory unless the caller explicitly opts into the release location.
        let dev = isDevelopment ?? (env["CLASH_VERGE_DEV"] == "1" || env["CLASH_VERGE_HOME"] != nil || !runningInAppBundle)
        self.isDevelopment = dev

        if let home {
            self.home = home
        } else if let override = env["CLASH_VERGE_HOME"], !override.isEmpty {
            self.home = URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            self.home = root.appendingPathComponent(dev ? Self.developmentBundleID : Self.releaseBundleID, isDirectory: true)
        }
    }

    public static var standard: AppPaths { AppPaths() }

    public var bundleID: String { isDevelopment ? Self.developmentBundleID : Self.releaseBundleID }

    public var configFile: URL { home.appendingPathComponent("verge.yaml") }
    public var clashFile: URL { home.appendingPathComponent("config.yaml") }
    public var profilesFile: URL { home.appendingPathComponent("profiles.yaml") }
    public var runtimeConfigFile: URL { home.appendingPathComponent("clash-verge.yaml") }
    public var dnsConfigFile: URL { home.appendingPathComponent("dns_config.yaml") }
    public var profilesDirectory: URL { home.appendingPathComponent("profiles", isDirectory: true) }
    public var logsDirectory: URL { home.appendingPathComponent("logs", isDirectory: true) }
    public var iconsDirectory: URL { home.appendingPathComponent("icons", isDirectory: true) }
    public var coreDirectory: URL { home.appendingPathComponent("cores", isDirectory: true) }
    public var latestLogFile: URL { logsDirectory.appendingPathComponent("latest.log") }
    public var coreLogFile: URL { logsDirectory.appendingPathComponent("core.log") }
    public var backupsDirectory: URL {
        home.appendingPathComponent(isDevelopment ? "clash-verge-rev-backup-dev" : "clash-verge-rev-backup", isDirectory: true)
    }
    public var downloadedCoresDirectory: URL {
        home.deletingLastPathComponent()
            .appendingPathComponent("\(bundleID)-cores", isDirectory: true)
    }

    public func profileFile(named name: String) -> URL {
        profilesDirectory.appendingPathComponent(name)
    }

    public func ensureDirectories() throws {
        let fm = FileManager.default
        for directory in [home, profilesDirectory, logsDirectory, iconsDirectory, backupsDirectory] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    /// Finds a usable mihomo binary. An explicit `CLASH_VERGE_CORE` always wins.
    public func locateCore(named name: String = "verge-mihomo") -> URL? {
        let env = ProcessInfo.processInfo.environment
        if let explicit = env["CLASH_VERGE_CORE"], !explicit.isEmpty {
            let url = URL(fileURLWithPath: (explicit as NSString).expandingTildeInPath)
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }

        var candidates: [URL] = []
        let executableDirectory = Bundle.main.executableURL?.deletingLastPathComponent()
        if let executableDirectory {
            candidates.append(executableDirectory.appendingPathComponent(name))
            candidates.append(executableDirectory.appendingPathComponent("mihomo"))
            candidates.append(executableDirectory.deletingLastPathComponent().appendingPathComponent("Resources").appendingPathComponent(name))
        }
        if let resources = Bundle.main.resourceURL {
            candidates.append(resources.appendingPathComponent(name))
            candidates.append(resources.appendingPathComponent("mihomo"))
            candidates.append(resources.appendingPathComponent("bin/\(name)"))
        }
        // A core explicitly chosen in the app lives in `cores/mihomo` and wins over
        // previously downloaded release/alpha builds.
        candidates.append(coreDirectory.appendingPathComponent("mihomo"))
        candidates.append(coreDirectory.appendingPathComponent(name))
        candidates.append(downloadedCoresDirectory.appendingPathComponent(name))
        candidates.append(URL(fileURLWithPath: "/opt/homebrew/bin/mihomo"))
        candidates.append(URL(fileURLWithPath: "/usr/local/bin/mihomo"))
        candidates.append(URL(fileURLWithPath: "/usr/bin/mihomo"))
        // Development checkouts: the repository root may contain a staged sidecar.
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        candidates.append(cwd.appendingPathComponent("Resources/\(name)"))
        candidates.append(cwd.appendingPathComponent("bin/\(name)"))

        if let path = env["PATH"] {
            for directory in path.split(separator: ":") {
                candidates.append(URL(fileURLWithPath: String(directory)).appendingPathComponent(name))
                candidates.append(URL(fileURLWithPath: String(directory)).appendingPathComponent("mihomo"))
            }
        }

        var seen = Set<String>()
        for candidate in candidates where seen.insert(candidate.path).inserted {
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate.standardizedFileURL
            }
        }
        return nil
    }
}

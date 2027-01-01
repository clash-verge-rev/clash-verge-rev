import Foundation
import ServiceManagement

public struct LaunchAgentPlist {
    /// Builds a LaunchAgent property list that runs the given executable at login.
    public static func make(bundleID: String, executablePath: String, labelSuffix: String? = nil) -> String {
        let suffix = labelSuffix?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let label = suffix.isEmpty ? bundleID : "\(bundleID).\(suffix)"
        let escapedLabel = xmlEscape(label)
        let escapedExecutable = xmlEscape(executablePath)

        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(escapedLabel)</string>
            <key>LimitLoadToSessionType</key>
            <string>Aqua</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(escapedExecutable)</string>
            </array>
            <key>RunAtLoad</key>
            <true/>
        </dict>
        </plist>
        """
    }

    static func xmlEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}

/// Enables or disables launching Clash Verge at login.
///
/// When running from a real `.app` bundle this uses `SMAppService.mainApp` (macOS 13+).
/// Otherwise (development builds, `swift run`, tests) it manages a per-user LaunchAgent plist.
public final class LaunchAtLoginService: @unchecked Sendable {
    public static let shared = LaunchAtLoginService()

    private let fileManager: FileManager
    private let homeDirectory: URL
    private let bundleID: String
    private let executablePath: String
    private let labelSuffix: String?
    private let usesServiceManagement: Bool
    private let managesLaunchctl: Bool

    public init(
        fileManager: FileManager = .default,
        homeDirectory: URL? = nil,
        useServiceManagement: Bool? = nil,
        bundleID: String? = nil,
        executablePath: String? = nil,
        labelSuffix: String? = nil
    ) {
        self.fileManager = fileManager
        self.homeDirectory = homeDirectory ?? fileManager.homeDirectoryForCurrentUser
        self.bundleID = bundleID ?? Bundle.main.bundleIdentifier ?? AppPaths.releaseBundleID
        self.executablePath = executablePath
            ?? Bundle.main.executablePath
            ?? CommandLine.arguments.first
            ?? "/Applications/Clash Verge.app/Contents/MacOS/ClashVerge"
        self.labelSuffix = labelSuffix

        let runningFromAppBundle = Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
        let resolvedUseSM = useServiceManagement ?? runningFromAppBundle
        self.usesServiceManagement = resolvedUseSM

        // Only poke the real launchd when we are managing the real ~/Library/LaunchAgents directory.
        let standardHome = fileManager.homeDirectoryForCurrentUser.standardizedFileURL
        let resolvedHome = (homeDirectory ?? standardHome).standardizedFileURL
        self.managesLaunchctl = !resolvedUseSM && resolvedHome == standardHome
    }

    public var launchAgentURL: URL {
        homeDirectory
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(bundleID).plist")
    }

    private var label: String {
        let suffix = labelSuffix?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return suffix.isEmpty ? bundleID : "\(bundleID).\(suffix)"
    }

    public var isEnabled: Bool {
        if usesServiceManagement {
            return SMAppService.mainApp.status == .enabled
        }
        return fileManager.fileExists(atPath: launchAgentURL.path)
    }

    public func setEnabled(_ enabled: Bool) throws {
        if usesServiceManagement {
            try setServiceManagementEnabled(enabled)
        } else {
            try setLaunchAgentEnabled(enabled)
        }
    }

    // MARK: SMAppService

    private func setServiceManagementEnabled(_ enabled: Bool) throws {
        let service = SMAppService.mainApp
        if enabled {
            if service.status == .enabled { return }
            do {
                try service.register()
            } catch {
                throw AppError("Unable to enable launch at login: \(error.localizedDescription)")
            }
        } else {
            let status = service.status
            if status == .notRegistered || status == .notFound { return }
            do {
                try service.unregister()
            } catch {
                throw AppError("Unable to disable launch at login: \(error.localizedDescription)")
            }
        }
    }

    // MARK: LaunchAgent plist

    private func setLaunchAgentEnabled(_ enabled: Bool) throws {
        let url = launchAgentURL
        if enabled {
            let directory = url.deletingLastPathComponent()
            do {
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
                let plist = LaunchAgentPlist.make(bundleID: bundleID, executablePath: executablePath, labelSuffix: labelSuffix)
                guard let data = plist.data(using: .utf8) else {
                    throw AppError("Unable to encode launch agent plist as UTF-8.")
                }
                try data.write(to: url, options: .atomic)
            } catch let error as AppError {
                throw error
            } catch {
                throw AppError("Unable to write launch agent: \(error.localizedDescription)")
            }

            if managesLaunchctl {
                let domain = "gui/\(getuid())"
                _ = try? ProcessExecution.run(executable: "/bin/launchctl", arguments: ["bootout", "\(domain)/\(label)"])
                _ = try? ProcessExecution.run(executable: "/bin/launchctl", arguments: ["bootstrap", domain, url.path])
            }
        } else {
            if managesLaunchctl {
                let domain = "gui/\(getuid())"
                _ = try? ProcessExecution.run(executable: "/bin/launchctl", arguments: ["bootout", "\(domain)/\(label)"])
            }
            if fileManager.fileExists(atPath: url.path) {
                do {
                    try fileManager.removeItem(at: url)
                } catch {
                    throw AppError("Unable to remove launch agent: \(error.localizedDescription)")
                }
            }
        }
    }
}

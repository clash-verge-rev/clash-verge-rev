import Foundation

/// Resolves the SwiftPM resource bundle in both `swift run` and the packaged `.app`.
///
/// SwiftPM's generated `Bundle.module` accessor only looks beside the executable or at
/// the `.app` root. A macOS application bundle must keep non-code resources inside
/// `Contents/Resources` to be code-signable, so the app uses this resolver instead.
enum AppResources {
    static let bundleName = "ClashVerge_ClashVerge.bundle"

    static let bundle: Bundle = {
        let fileName = AppResources.bundleName
        var candidates: [URL] = []
        if let resourceURL = Bundle.main.resourceURL {
            candidates.append(resourceURL.appendingPathComponent(fileName, isDirectory: true))
        }
        candidates.append(Bundle.main.bundleURL.appendingPathComponent(fileName, isDirectory: true))
        candidates.append(Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/\(fileName)", isDirectory: true))
        if let executable = Bundle.main.executableURL {
            candidates.append(executable.deletingLastPathComponent().appendingPathComponent(fileName, isDirectory: true))
        }
        candidates.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true).appendingPathComponent(fileName, isDirectory: true))
        for candidate in candidates {
            if FileManager.default.fileExists(atPath: candidate.appendingPathComponent("Info.plist").path),
               let bundle = Bundle(url: candidate) {
                return bundle
            }
        }
        return Bundle.main
    }()
}

// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "ClashVerge",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v13),
    ],
    products: [
        .library(name: "ClashVergeCore", targets: ["ClashVergeCore"]),
        .executable(name: "ClashVerge", targets: ["ClashVerge"]),
        .executable(name: "ClashVergeScriptRunner", targets: ["ClashVergeScriptRunner"]),
    ],
    targets: [
        .target(
            name: "ClashVergeCore",
            path: "Sources/ClashVergeCore"
        ),
        .executableTarget(
            name: "ClashVerge",
            dependencies: ["ClashVergeCore"],
            path: "Sources/ClashVerge",
            resources: [
                .copy("Resources/locales"),
                .copy("Resources/icon.png"),
            ]
        ),
        .executableTarget(
            name: "ClashVergeScriptRunner",
            path: "Sources/ClashVergeScriptRunner",
            linkerSettings: [
                .linkedFramework("JavaScriptCore"),
            ]
        ),
        .testTarget(
            name: "ClashVergeCoreTests",
            dependencies: ["ClashVergeCore"],
            path: "Tests/ClashVergeCoreTests"
        ),
    ],
    swiftLanguageVersions: [.v5]
)

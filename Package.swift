// swift-tools-version:6.0
import Foundation
import PackageDescription

/// Rules for one special library. Most people don't need any. See docs/development.md, "Your own rules".
let hasMyRules = FileManager.default.fileExists(atPath: Context.packageDirectory + "/Sources/MyRules")
let myRules: [Target.Dependency] = hasMyRules ? ["MyRules"] : []
let settings: [SwiftSetting] = hasMyRules ? [.define("MY_RULES")] : []

let package = Package(
    name: "EchoLibrary",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "EchoLibraryCore"),
        .executableTarget(name: "EchoLibrary", dependencies: ["EchoLibraryCore"] + myRules, swiftSettings: settings),
        .testTarget(
            name: "EchoLibraryTests", dependencies: ["EchoLibraryCore", "EchoLibrary"] + myRules, resources: [.copy("Fixtures")],
            swiftSettings: settings),
    ] + (hasMyRules ? [.target(name: "MyRules", dependencies: ["EchoLibraryCore"])] : [])
)

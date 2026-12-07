// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GravityUnlocker",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "gravity", targets: ["GravityCLI"]),
        .executable(name: "GravityUnlocker", targets: ["GravityUnlocker"]),
        .executable(name: "antipatch", targets: ["AntiPatch"])
    ],
    targets: [
        .target(name: "GravityCore", resources: [.copy("Resources/Profiles")]),
        .executableTarget(name: "GravityCLI", dependencies: ["GravityCore"]),
        .executableTarget(name: "GravityUnlocker", dependencies: ["GravityCore"]),
        .executableTarget(name: "AntiPatch", dependencies: ["GravityCore"]),
        .testTarget(name: "GravityCoreTests", dependencies: ["GravityCore"]),
        .testTarget(name: "AntiPatchTests", dependencies: ["AntiPatch"])
    ]
)

// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GravityUnlocker",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "gravity", targets: ["GravityCLI"]),
        .executable(name: "GravityUnlocker", targets: ["GravityUnlocker"])
    ],
    targets: [
        .target(name: "GravityCore", resources: [.copy("Resources/Profiles")]),
        .executableTarget(name: "GravityCLI", dependencies: ["GravityCore"]),
        .executableTarget(name: "GravityUnlocker", dependencies: ["GravityCore"]),
        .testTarget(name: "GravityCoreTests", dependencies: ["GravityCore"])
    ]
)

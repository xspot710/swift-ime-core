// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "swift-ime-core",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [
        .library(name: "InputCore", targets: ["InputCore"]),
        .executable(name: "ime-demo", targets: ["ime-demo"])
    ],
    targets: [
        .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3"),
        .target(name: "InputCore", dependencies: ["CSQLite"]),
        .executableTarget(name: "ime-demo", dependencies: ["InputCore"]),
        .testTarget(name: "InputCoreTests", dependencies: ["InputCore"])
    ]
)

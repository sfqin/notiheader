// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "NotiHeader",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "NotiHeader", targets: ["NotiHeader"]),
        .executable(name: "nh", targets: ["nh"]),
        .library(name: "NotiCore", targets: ["NotiCore"]),
    ],
    targets: [
        .target(
            name: "NotiCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "NotiHeader",
            dependencies: ["NotiCore"]
        ),
        .executableTarget(
            name: "nh",
            dependencies: ["NotiCore"]
        ),
        .testTarget(
            name: "NotiCoreTests",
            dependencies: ["NotiCore"]
        ),
    ]
)

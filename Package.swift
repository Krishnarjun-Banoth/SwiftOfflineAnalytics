// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SwiftOfflineAnalytics",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "AnalyticsCore", targets: ["AnalyticsCore"]),
        .library(name: "SQLiteOutbox", targets: ["SQLiteOutbox"]),
        .library(name: "AnalyticsHTTP", targets: ["AnalyticsHTTP"]),
        .executable(name: "ReplayDemo", targets: ["ReplayDemo"])
    ],
    targets: [
        .target(name: "AnalyticsCore"),
        .target(name: "AnalyticsHTTP", dependencies: ["AnalyticsCore"]),
        .systemLibrary(name: "CSQLite"),
        .target(name: "SQLiteOutbox", dependencies: ["AnalyticsCore", "CSQLite"]),
        .executableTarget(name: "ReplayDemo", dependencies: ["SQLiteOutbox"]),
        .testTarget(name: "AnalyticsTests", dependencies: ["SQLiteOutbox", "AnalyticsHTTP", "CSQLite"])
    ]
)

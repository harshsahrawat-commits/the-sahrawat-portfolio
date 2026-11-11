// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TSP",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "TSPCore", targets: ["TSPCore"]),
        .executable(name: "TSPApp", targets: ["TSPApp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/vapor/postgres-nio.git", from: "1.33.0"),
    ],
    targets: [
        .target(
            name: "TSPCore",
            dependencies: [.product(name: "PostgresNIO", package: "postgres-nio")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "TSPApp",
            dependencies: ["TSPCore"],
            resources: [.copy("Resources/Fonts")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "TSPCoreTests",
            dependencies: ["TSPCore"],
            resources: [.copy("Fixtures")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)

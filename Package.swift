// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Posa",
    defaultLocalization: "fr",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Posa", targets: ["Posa"])
    ],
    dependencies: [
        // Updates only. Exact version: a new one is read before it is adopted.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.1")
    ],
    targets: [
        .target(
            name: "PosaCore",
            dependencies: [.product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/Posa",
            exclude: ["App/main.swift", "App/PosaIntents.swift"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("QuickLookThumbnailing"),
                .linkedFramework("Quartz"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        ),
        .executableTarget(
            name: "Posa",
            dependencies: ["PosaCore"],
            path: "Sources/Posa/App",
            exclude: ["AppDelegate.swift", "ShelfWindowCoordinator.swift", "ExternalInputRouter.swift"],
            sources: ["main.swift", "PosaIntents.swift"]
        ),
        .testTarget(
            name: "PosaTests",
            dependencies: ["PosaCore"],
            path: "Tests/PosaTests"
        )
    ]
)

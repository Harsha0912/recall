// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Recall",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "recall", targets: ["RecallCLI"]),
        .executable(name: "RecallApp", targets: ["RecallApp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
        // SQLite with every page encrypted. Ships as a prebuilt framework, so
        // nobody has to install SQLCipher with Homebrew. See DECISIONS.md.
        .package(url: "https://github.com/sqlcipher/SQLCipher.swift.git", from: "4.20.0"),
    ],
    targets: [
        // Plain models and rules. No screen capture, no database.
        .target(name: "RecallCore"),

        // The encrypted database and the key that unlocks it.
        .target(
            name: "RecallStorage",
            dependencies: [
                "RecallCore",
                .product(name: "SQLCipher", package: "SQLCipher.swift"),
            ]
        ),

        // Reads what is on screen: app, window title, text, browser URL.
        .target(name: "RecallScreen", dependencies: ["RecallCore"]),

        // Milestone 2: audio capture and transcription.
        .target(name: "RecallAudio", dependencies: ["RecallCore"]),

        // Milestone 2: localhost REST and MCP server.
        .target(name: "RecallServer", dependencies: ["RecallCore"]),

        // Glue shared by the app and the CLI.
        .target(
            name: "RecallKit",
            dependencies: ["RecallCore", "RecallStorage", "RecallScreen", "RecallAudio"]
        ),

        .executableTarget(
            name: "RecallCLI",
            dependencies: [
                "RecallKit",
                "RecallCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .executableTarget(name: "RecallApp", dependencies: ["RecallKit", "RecallCore"]),

        .testTarget(
            name: "RecallCLITests",
            dependencies: ["RecallCLI", .product(name: "ArgumentParser", package: "swift-argument-parser")]
        ),
        .testTarget(name: "RecallCoreTests", dependencies: ["RecallCore"]),
        .testTarget(name: "RecallStorageTests", dependencies: ["RecallStorage", "RecallCore"]),
        .testTarget(name: "RecallScreenTests", dependencies: ["RecallScreen", "RecallCore"]),
        .testTarget(name: "RecallAudioTests", dependencies: ["RecallAudio", "RecallCore"]),
        .testTarget(
            name: "RecallKitTests",
            dependencies: ["RecallKit", "RecallCore", "RecallStorage", "RecallScreen"]
        ),
    ]
)

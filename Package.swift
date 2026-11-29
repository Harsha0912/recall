// swift-tools-version: 6.2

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
        // Speech to text (Parakeet) and speaker labels on the Neural Engine.
        // Pinned to the version bench/ measured. Only the Diarizer trait is on,
        // which leaves out text to speech and a prebuilt text normalizer.
        .package(
            url: "https://github.com/FluidInference/FluidAudio.git",
            exact: "0.18.3",
            traits: ["Diarizer"]
        ),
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
        // Milestone 2 adds the visual record, which saves through RecallStorage.
        .target(name: "RecallScreen", dependencies: ["RecallCore", "RecallStorage"]),

        // Milestone 2: audio capture and transcription. Saves through RecallStorage.
        // FluidAudio is only imported by the files in RecallAudio/Engines.
        .target(
            name: "RecallAudio",
            dependencies: [
                "RecallCore",
                "RecallStorage",
                .product(name: "FluidAudio", package: "FluidAudio"),
            ]
        ),

        // Glue shared by the app and the CLI.
        .target(
            name: "RecallKit",
            dependencies: ["RecallCore", "RecallStorage", "RecallScreen", "RecallAudio"]
        ),

        // Milestone 2: localhost REST and MCP server. It sits on top of
        // RecallKit so it can pause recording and delete recent history.
        .target(
            name: "RecallServer",
            dependencies: ["RecallCore", "RecallStorage", "RecallKit"]
        ),

        .executableTarget(
            name: "RecallCLI",
            dependencies: [
                "RecallKit",
                "RecallCore",
                "RecallServer",
                "RecallAudio",
                "RecallStorage",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .executableTarget(
            name: "RecallApp",
            dependencies: ["RecallKit", "RecallCore", "RecallStorage", "RecallServer"]
        ),

        .testTarget(name: "RecallCoreTests", dependencies: ["RecallCore"]),
        .testTarget(name: "RecallStorageTests", dependencies: ["RecallStorage", "RecallCore"]),
        .testTarget(
            name: "RecallScreenTests",
            dependencies: ["RecallScreen", "RecallCore", "RecallStorage"]
        ),
        .testTarget(
            name: "RecallAudioTests",
            dependencies: ["RecallAudio", "RecallCore", "RecallStorage"]
        ),
        .testTarget(
            name: "RecallKitTests",
            dependencies: [
                "RecallKit", "RecallCore", "RecallStorage", "RecallScreen", "RecallAudio",
            ]
        ),
        .testTarget(
            name: "RecallServerTests",
            dependencies: ["RecallServer", "RecallKit", "RecallCore", "RecallStorage"]
        ),
        // The two programs keep their logic in RecallKit, so these only
        // check the wiring that has to live in the program itself.
        .testTarget(name: "RecallCLITests", dependencies: ["RecallCLI", "RecallKit"]),
        .testTarget(
            name: "RecallAppTests",
            dependencies: ["RecallApp", "RecallKit", "RecallCore"]
        ),
    ]
)

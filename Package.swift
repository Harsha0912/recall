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
        .package(url: "https://github.com/sqlcipher/SQLCipher.swift.git", from: "4.20.0"),
        .package(
            url: "https://github.com/FluidInference/FluidAudio.git",
            exact: "0.18.3",
            traits: ["Diarizer"]
        ),
        .package(url: "https://github.com/jkrukowski/swift-embeddings.git", exact: "0.1.1"),
        .package(url: "https://github.com/jkrukowski/swift-safetensors.git", from: "0.1.1"),
        .package(url: "https://github.com/huggingface/swift-transformers.git", from: "1.4.0"),
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
    ],
    targets: [
        .target(name: "RecallCore"),

        .target(
            name: "RecallStorage",
            dependencies: [
                "RecallCore",
                .product(name: "SQLCipher", package: "SQLCipher.swift"),
            ]
        ),

        .target(name: "RecallKeychain", dependencies: ["RecallStorage"]),

        .target(name: "RecallDrive"),

        .target(name: "RecallScreen", dependencies: ["RecallCore", "RecallStorage"]),

        .target(
            name: "RecallAudio",
            dependencies: [
                "RecallCore",
                "RecallStorage",
                .product(name: "FluidAudio", package: "FluidAudio"),
            ]
        ),

        .target(
            name: "RecallEmbeddings",
            dependencies: [
                "RecallCore",
                .product(name: "Embeddings", package: "swift-embeddings"),
                .product(name: "Safetensors", package: "swift-safetensors"),
                .product(name: "Tokenizers", package: "swift-transformers"),
            ]
        ),

        .target(
            name: "RecallKit",
            dependencies: [
                "RecallCore", "RecallStorage", "RecallKeychain", "RecallScreen", "RecallAudio",
                "RecallEmbeddings", "RecallDrive",
            ]
        ),

        .target(
            name: "RecallServer",
            dependencies: [
                "RecallCore", "RecallStorage", "RecallScreen", "RecallKit", "RecallEmbeddings",
            ],
            resources: [.copy("SearchPage")]
        ),

        .executableTarget(
            name: "RecallCLI",
            dependencies: [
                "RecallKit",
                "RecallCore",
                "RecallServer",
                "RecallAudio",
                "RecallStorage",
                "RecallKeychain",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .executableTarget(
            name: "RecallApp",
            dependencies: [
                "RecallKit", "RecallCore", "RecallStorage", "RecallServer", "RecallEmbeddings",
                "RecallAudio", "RecallDrive",
                .product(name: "Sparkle", package: "Sparkle"),
            ]
        ),

        .executableTarget(
            name: "RecallTestHelper",
            dependencies: ["RecallStorage", "RecallCore", "RecallKit"],
            path: "Tests/RecallTestHelper"
        ),

        .executableTarget(
            name: "RecallUpdateProbe",
            dependencies: [
                "RecallCore", "RecallKit", "RecallServer", "RecallStorage", "RecallTestSupport",
            ],
            path: "Tests/RecallUpdateProbe"
        ),

        .target(
            name: "RecallProcessTestSupport",
            path: "Tests/RecallProcessTestSupport"
        ),

        .target(
            name: "RecallTestSupport",
            dependencies: ["RecallKit", "RecallServer", "RecallStorage", "RecallEmbeddings"],
            path: "Tests/RecallTestSupport"
        ),

        .executableTarget(
            name: "RecallBench",
            dependencies: ["RecallCore", "RecallStorage", "RecallScreen", "RecallAudio"],
            path: "Tests/RecallBench"
        ),

        .testTarget(name: "RecallCoreTests", dependencies: ["RecallCore"]),
        .testTarget(
            name: "RecallKeychainTests",
            dependencies: ["RecallKeychain", "RecallStorage"]
        ),
        .testTarget(
            name: "RecallStorageTests",
            dependencies: [
                "RecallStorage", "RecallCore", "RecallProcessTestSupport", "RecallTestHelper",
                .product(name: "SQLCipher", package: "SQLCipher.swift"),
            ]
        ),
        .testTarget(
            name: "RecallScreenTests",
            dependencies: [
                "RecallScreen", "RecallCore", "RecallStorage", "RecallProcessTestSupport",
            ]
        ),
        .testTarget(
            name: "RecallAudioTests",
            dependencies: [
                "RecallAudio", "RecallCore", "RecallStorage",
                .product(name: "FluidAudio", package: "FluidAudio"),
            ]
        ),
        .testTarget(
            name: "RecallEmbeddingsTests",
            dependencies: [
                "RecallEmbeddings", "RecallTestSupport",
                .product(name: "Embeddings", package: "swift-embeddings"),
                .product(name: "Safetensors", package: "swift-safetensors"),
            ]
        ),
        .testTarget(name: "RecallDriveTests", dependencies: ["RecallDrive"]),
        .testTarget(
            name: "RecallKitTests",
            dependencies: [
                "RecallKit", "RecallCore", "RecallStorage", "RecallScreen", "RecallAudio",
                "RecallEmbeddings", "RecallDrive", "RecallProcessTestSupport", "RecallTestSupport",
                "RecallUpdateProbe", "RecallTestHelper",
            ]
        ),
        .testTarget(
            name: "RecallServerTests",
            dependencies: [
                "RecallServer", "RecallKit", "RecallCore", "RecallStorage", "RecallScreen",
                "RecallEmbeddings", "RecallProcessTestSupport", "RecallTestSupport",
            ]
        ),
        .testTarget(
            name: "RecallCLITests",
            dependencies: ["RecallCLI", "RecallKit", "RecallCore", "RecallProcessTestSupport"]
        ),
        .testTarget(
            name: "RecallAppTests",
            dependencies: [
                "RecallApp", "RecallKit", "RecallCore", "RecallProcessTestSupport",
                "RecallTestSupport",
            ]
        ),
    ]
)

let appAndAudioTests: Set = ["RecallAppTests", "RecallAudioTests"]

switch Context.environment["RECALL_TEST_PART"] {
case nil, "", "all":
    break
case "app-and-audio":
    package.targets.removeAll { $0.type == .test && !appAndAudioTests.contains($0.name) }
case "others":
    package.targets.removeAll { $0.type == .test && appAndAudioTests.contains($0.name) }
case let part?:
    fatalError("unknown RECALL_TEST_PART: \(part)")
}

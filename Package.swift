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
        .executable(name: "recall-digest-worker", targets: ["RecallDigestWorker"]),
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
    ],
    targets: [
        .target(name: "RecallCore"),

        .target(name: "RecallDigest"),

        .binaryTarget(
            name: "llama",
            url:
                "https://github.com/ggml-org/llama.cpp/releases/download/b13171/llama-b13171-xcframework.zip",
            checksum: "63ce4af225bd12da9bfde5afe81bcb4e98c9e18a7d8ca6781e8dbc978870a271"
        ),

        .target(name: "RecallLlama", dependencies: ["llama", "RecallDigest"]),

        .executableTarget(
            name: "RecallDigestWorker",
            dependencies: ["RecallDigest", "RecallLlama", "RecallCore"]
        ),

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
                "RecallEmbeddings", "RecallDigest", "RecallDrive",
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
            ]
        ),

        .executableTarget(
            name: "RecallTestHelper",
            dependencies: ["RecallStorage", "RecallCore"],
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
            name: "RecallTestSupport",
            dependencies: ["RecallKit", "RecallServer", "RecallStorage", "RecallEmbeddings"],
            path: "Tests/RecallTestSupport"
        ),

        .executableTarget(
            name: "RecallBench",
            dependencies: ["RecallCore", "RecallStorage", "RecallScreen", "RecallAudio"],
            path: "Tests/RecallBench"
        ),

        .executableTarget(
            name: "RecallDigestBench",
            dependencies: [
                "RecallKit", "RecallCore", "RecallStorage", "RecallEmbeddings", "RecallDigest",
            ],
            path: "Tests/RecallDigestBench"
        ),

        .testTarget(name: "RecallCoreTests", dependencies: ["RecallCore"]),
        .testTarget(
            name: "RecallKeychainTests",
            dependencies: ["RecallKeychain", "RecallStorage"]
        ),
        .testTarget(
            name: "RecallStorageTests",
            dependencies: ["RecallStorage", "RecallCore", "RecallTestHelper"]
        ),
        .testTarget(
            name: "RecallScreenTests",
            dependencies: ["RecallScreen", "RecallCore", "RecallStorage"]
        ),
        .testTarget(
            name: "RecallAudioTests",
            dependencies: ["RecallAudio", "RecallCore", "RecallStorage"]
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
                "RecallEmbeddings", "RecallDigest", "RecallDrive", "RecallTestSupport",
                "RecallUpdateProbe",
            ]
        ),
        .testTarget(
            name: "RecallServerTests",
            dependencies: [
                "RecallServer", "RecallKit", "RecallCore", "RecallStorage", "RecallScreen",
                "RecallEmbeddings", "RecallTestSupport",
            ]
        ),
        .testTarget(
            name: "RecallCLITests",
            dependencies: ["RecallCLI", "RecallKit", "RecallCore"]
        ),
        .testTarget(
            name: "RecallAppTests",
            dependencies: ["RecallApp", "RecallKit", "RecallCore", "RecallTestSupport"]
        ),
    ]
)

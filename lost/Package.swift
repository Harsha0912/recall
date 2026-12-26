// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "end-words",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(
            url: "https://github.com/FluidInference/FluidAudio.git",
            revision: "c8b41f98eae668794dd0083bbe028fe7e6585051"
        )
    ],
    targets: [
        .executableTarget(
            name: "end-words",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")]
        )
    ]
)

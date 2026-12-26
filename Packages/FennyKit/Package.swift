// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FennyKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "FennyCore", targets: ["FennyCore"]),
        .library(name: "FennyAudio", targets: ["FennyAudio"]),
        .library(name: "FennySystem", targets: ["FennySystem"]),
        .library(name: "FennyWhisperMLX", targets: ["FennyWhisperMLX"]),
    ],
    dependencies: [
        .package(url: "https://github.com/ml-explore/mlx-swift", from: "0.32.3"),
    ],
    targets: [
        .target(name: "FennyCore"),
        .target(name: "FennyAudio", dependencies: ["FennyCore"]),
        .target(name: "FennySystem", dependencies: ["FennyCore"]),
        .target(
            name: "FennyWhisperMLX",
            dependencies: [
                "FennyCore",
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXNN", package: "mlx-swift"),
                .product(name: "MLXFast", package: "mlx-swift"),
            ],
            resources: [.copy("Resources/mel_filters_128.bin"), .copy("Resources/mel_filters_80.bin"), .copy("Resources/multilingual.tiktoken")]
        ),
        .executableTarget(name: "whisper-mlx-cli", dependencies: ["FennyCore", "FennyWhisperMLX", .product(name: "MLX", package: "mlx-swift")]),
        .testTarget(name: "FennyCoreTests", dependencies: ["FennyCore"]),
        // Pure model-manager logic only (paths, hashes, install checks): no MLX op runs here.
        .testTarget(name: "FennyWhisperMLXTests", dependencies: ["FennyWhisperMLX"]),
        .testTarget(name: "FennySystemTests", dependencies: ["FennySystem", "FennyAudio", "FennyCore"]),
    ]
)

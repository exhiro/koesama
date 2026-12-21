// swift-tools-version:6.0
// KoeSama のエンジン（音声認識と整え）。アプリ（app/）の子プロセスとして動き、標準入出力で1行1JSONをやりとりする。
// 部品は ../tools/swift-deps.sh で .deps/ に取り、Sudachi は ./build.sh が cargo で作る。
import Foundation
import PackageDescription

let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path

let package = Package(
    name: "koesama-engine",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: ".deps/mlx-swift"),
        .package(path: ".deps/mlx-swift-lm"),
        .package(url: "https://github.com/huggingface/swift-transformers", exact: "1.4.0"),
    ],
    targets: [
        .systemLibrary(name: "CSudachi", path: "Sources/CSudachi"),
        // numpy と同じ float32 の FFT（pocketfft、BSD-3-Clause）。前処理を Python 版と最後の桁まで同じにする
        .target(name: "CPocketFFT", path: "Sources/CPocketFFT", exclude: ["LICENSE.md"], cxxSettings: [.unsafeFlags(["-O3"])]),
        .target(
            name: "KoeSamaEngine",
            dependencies: [
                "CSudachi",
                "CPocketFFT",
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXNN", package: "mlx-swift"),
                .product(name: "MLXLLM", package: "mlx-swift-lm"),
                .product(name: "MLXVLM", package: "mlx-swift-lm"),  // 2.0: Glimmer（画像も読む作り）。同じ mlx-swift-lm の中の部品
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "Tokenizers", package: "swift-transformers"),
            ],
            linkerSettings: [.unsafeFlags(["-L\(here)/sudachi/target/release"])]
        ),
        .executableTarget(name: "koesama-engine", dependencies: [
            "KoeSamaEngine",
            .product(name: "MLX", package: "mlx-swift"),
        ]),
    ]
)

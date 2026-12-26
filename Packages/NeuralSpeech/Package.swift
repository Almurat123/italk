// swift-tools-version: 6.2
import PackageDescription

// Lightweight on-device streaming neural TTS powered by sherpa-onnx (VITS / MeloTTS, pure CPU, low heat, sub-0.2 RTF on iPhone).
let package = Package(
    name: "NeuralSpeech",
    platforms: [.iOS(.v26), .macOS(.v15)],
    products: [.library(name: "NeuralSpeech", targets: ["NeuralSpeech"])],
    dependencies: [
        .package(url: "https://github.com/k2-fsa/sherpa-onnx", exact: "2.0.1"),
    ],
    targets: [
        .target(
            name: "NeuralSpeech",
            dependencies: [
                .product(name: "sherpa-onnx", package: "sherpa-onnx"),
            ]
        ),

    ]
)

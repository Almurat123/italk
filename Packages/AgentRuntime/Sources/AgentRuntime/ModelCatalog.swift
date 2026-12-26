import Foundation

/// Versioned list of downloadable models. The bundled `model-manifest.json` is the source of truth: every file is pinned
/// by size and SHA-256; sources are interchangeable URL rules. The same JSON can later be published by the iTalk CDN.
/// `residentBytes` is peak MLX memory measured on a Mac; `maxAutonomy` starts conservative (see `autonomySource`).
public struct ModelManifest: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var manifestVersion: String
    public var generatedAt: Date
    public var artifacts: [ModelArtifact]
}

public enum ModelCatalog {
    public static let manifest: ModelManifest = {
        guard let url = Bundle.module.url(forResource: "model-manifest", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let m = try? AgentCoding.decoder().decode(ModelManifest.self, from: data) else {
            preconditionFailure("bundled model-manifest.json missing or invalid")
        }
        return m
    }()
    /// Language models (the chat model picker).
    public static var all: [ModelArtifact] { manifest.artifacts.filter { ($0.role ?? .languageModel) == .languageModel } }
    /// Dedicated visual understanding models, never offered as chat models.
    public static var vision: [ModelArtifact] { manifest.artifacts.filter { $0.role == .visionModel } }
    // IT-1225-VOICE17 (CustomVoiceEngine.swift). Desktop only implements the two sherpa-onnx engines.
    public static let customVoice17ID = "qwen3-tts-1.7b-customvoice-4bit-mlx"
    public static var speech: [ModelArtifact] {
        let speech = manifest.artifacts.filter { $0.role == .speechSynthesis }
        #if os(iOS)
        return speech
        #else
        return speech.filter { $0.id != customVoice17ID }
        #endif
    }
    public static var meloTTS: ModelArtifact? { speech.first { $0.id == "vits-melo-tts-zh-en" } }
    public static var vitsZhLL: ModelArtifact? { speech.first { $0.id == "vits-zh-ll" } }
    public static var qwen35_0_8b_4bit: ModelArtifact { all.first { $0.id == "qwen3.5-0.8b-4bit" }! }
    public static var qwen35_2b_4bit: ModelArtifact { all.first { $0.id == "qwen3.5-2b-4bit" }! }
}

import Foundation
import SherpaOnnx

/// CPU-only speaker embedding extractor. Calls are serialized; the embedding
/// and recorded PCM are never uploaded or written to disk by this component.
public final class LocalSpeakerVerifier: @unchecked Sendable {
    private let lock = NSLock()
    private let extractor: SherpaOnnxSpeakerEmbeddingExtractorWrapper

    public init(modelURL: URL) throws {
        var config = sherpaOnnxSpeakerEmbeddingExtractorConfig(model: modelURL.path, numThreads: 1, provider: "cpu")
        let extractor = withUnsafePointer(to: &config) { SherpaOnnxSpeakerEmbeddingExtractorWrapper(config: $0) }
        guard extractor.impl != nil, extractor.dim > 0 else {
            throw NSError(domain: "LocalSpeakerVerifier", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法加载本地声纹模型"])
        }
        self.extractor = extractor
    }

    public func embedding(_ pcm: [Float]) -> [Float]? {
        guard pcm.count >= 12_800, pcm.count <= 96_000, pcm.allSatisfy({ $0.isFinite }) else { return nil }
        return lock.withLock {
            let stream = extractor.createStream()
            guard stream.impl != nil else { return nil }
            stream.acceptWaveform(samples: pcm, sampleRate: 16_000)
            stream.inputFinished()
            guard extractor.isReady(stream: stream) else { return nil }
            let vector = extractor.compute(stream: stream)
            guard !vector.isEmpty, vector.allSatisfy({ $0.isFinite }) else { return nil }
            let norm = sqrt(vector.reduce(Float(0)) { $0 + $1 * $1 })
            guard norm.isFinite, norm > 0 else { return nil }
            return vector.map { $0 / norm }
        }
    }

    public static func similarity(_ a: [Float], _ b: [Float]) -> Float {
        guard !a.isEmpty, a.count == b.count else { return -1 }
        let dot = zip(a, b).reduce(Float(0)) { $0 + $1.0 * $1.1 }
        let norm = sqrt(a.reduce(Float(0)) { $0 + $1 * $1 } * b.reduce(Float(0)) { $0 + $1 * $1 })
        return norm > 0 && dot.isFinite && norm.isFinite ? dot / norm : -1
    }
}

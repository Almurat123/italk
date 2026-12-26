// Adapted from RumiLabs/Qwen3-TTS-12Hz-1.7B-CustomVoice-MLX-4bit, swift/TTSTalker.swift
// Revision 88cc8bd5a202c7f2c2fbb486a75e636da1007714 (Apache-2.0, see LICENSE-CustomVoice.txt).
// IT-1225-VOICE17. Internal-only, pinned unsharded weights, cancellable streaming, caller-managed chunking.
// TTSTalker.swift — Qwen3-TTS-12Hz talker + code predictor (MLX-Swift port).
//
// Faithful port of mlx_audio.tts.models.qwen3_tts.talker (Python MLX reference,
// jedi-003 qwen3-tts-venv). Gate: greedy code-stream parity vs
// audio/docs/data/tts_port_goldens_greedy (see TTS_SWIFT_PORT_PLAN.md Phase 2).
//
// Architecture (qwen3-tts-1.7b-customvoice-int4 config):
//   Talker: 28L × 2048h, 16 Q / 8 KV heads × head_dim 128, RoPE θ=1e6 (the reference
//           uses interleaved MRoPE, but TTS feeds identical positions on all 3 axes,
//           which degenerates exactly to standard RoPE — verified against
//           apply_interleaved_mrope: where(t==h==w) ⇒ identity), q/k RMSNorm,
//           SwiGLU MLP (6144), codec vocab 3072, text vocab 151936 via ResizeMLP.
//   Code predictor: 5L × 1024h (16/8 heads × 128), vocab 2048, 15 per-step
//           embeddings (at talker hidden 2048) + 15 per-step lm_heads,
//           small_to_mtp_projection 2048→1024.
// All Linears INT4 group-64 affine-quantized (weight u32 + scales + biases);
// norms/embeddings fp16.

import Foundation
import MLX
import MLXNN

// MARK: - weights

final class TTSWeights {
    let tensors: [String: MLXArray]
    private let table: FileHandle
    private let tableStart: UInt64
    private static let rowBytes = TalkerSpec.hidden * MemoryLayout<UInt16>.size

    init(safetensorsURL: URL) throws {
        // IT-1225-PLAYOUT (AssistantCore/CallStream.swift). The 622 MB BF16 word table
        // is used only at prefill. Keep its file open, never materialize it on the GPU.
        let key = "talker.model.text_embedding.weight"
        let file = try FileHandle(forReadingFrom: safetensorsURL)
        guard let prefix = try file.read(upToCount: 8), prefix.count == 8 else { throw CustomVoiceError.missing }
        let size = UInt64(littleEndian: prefix.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) })
        guard size > 0, size <= 4_194_304,
              let header = try file.read(upToCount: Int(size)), header.count == Int(size),
              let entries = try JSONSerialization.jsonObject(with: header) as? [String: Any],
              let entry = entries[key] as? [String: Any], entry["dtype"] as? String == "BF16",
              entry["shape"] as? [Int] == [TalkerSpec.textVocab, TalkerSpec.hidden],
              let range = entry["data_offsets"] as? [Int], range.count == 2,
              range[0] >= 0, range[1] >= range[0], range[1] - range[0] == TalkerSpec.textVocab * Self.rowBytes,
              UInt64(range[1]) + 8 + size <= (try file.seekToEnd()) else { throw CustomVoiceError.missing }
        table = file
        tableStart = 8 + size + UInt64(range[0])
        var all = try MLX.loadArrays(url: safetensorsURL)
        guard all.removeValue(forKey: key) != nil else { throw CustomVoiceError.missing }
        eval(Array(all.values))
        tensors = all
    }

    // The CustomVoiceEngine actor serializes seeks and validates the pinned file before load.
    func textRows(_ ids: [Int]) throws -> MLXArray {
        var bytes = Data(capacity: Self.rowBytes * ids.count)
        for id in ids {
            guard (0..<TalkerSpec.textVocab).contains(id) else { throw CustomVoiceError.generation }
            try table.seek(toOffset: tableStart + UInt64(id * Self.rowBytes))
            guard let row = try table.read(upToCount: Self.rowBytes), row.count == Self.rowBytes
            else { throw CustomVoiceError.missing }
            bytes.append(row)
        }
        return MLXArray(bytes, [1, ids.count, TalkerSpec.hidden], dtype: .bfloat16)
    }
    func t(_ key: String) -> MLXArray {
        guard let v = tensors[key] else { fatalError("missing weight: \(key)") }
        return v
    }
    func has(_ key: String) -> Bool { tensors[key] != nil }
}

/// INT4 g64 affine quantized linear (matches mlx quantize/dequantize layout).
struct QLinear {
    let w: MLXArray, scales: MLXArray, biases: MLXArray, bias: MLXArray?
    let groupSize = 64, bits = 4
    init(_ wt: TTSWeights, _ prefix: String) {
        w = wt.t("\(prefix).weight")
        scales = wt.t("\(prefix).scales")
        biases = wt.t("\(prefix).biases")
        bias = wt.has("\(prefix).bias") ? wt.t("\(prefix).bias") : nil
    }
    func callAsFunction(_ x: MLXArray) -> MLXArray {
        var y = quantizedMM(x, w, scales: scales, biases: biases,
                                transpose: true, groupSize: groupSize, bits: bits)
        if let b = bias { y = y + b }
        return y
    }
}

struct RMSNormW {
    let weight: MLXArray, eps: Float
    init(_ wt: TTSWeights, _ key: String, eps: Float = 1e-6) {
        weight = wt.t(key); self.eps = eps
    }
    func callAsFunction(_ x: MLXArray) -> MLXArray {
        MLXFast.rmsNorm(x, weight: weight, eps: eps)
    }
}

// MARK: - KV cache

final class KV {
    var k: MLXArray?
    var v: MLXArray?
    var offset = 0
    func update(_ nk: MLXArray, _ nv: MLXArray) -> (MLXArray, MLXArray) {
        if let ok = k, let ov = v {
            k = concatenated([ok, nk], axis: 2)
            v = concatenated([ov, nv], axis: 2)
        } else { k = nk; v = nv }
        offset += nk.dim(2)
        return (k!, v!)
    }
    func reset() { k = nil; v = nil; offset = 0 }
}


// MARK: - transformer block (shared shape for talker + code predictor)

struct Block {
    let qProj, kProj, vProj, oProj, gate, up, down: QLinear
    let qNorm, kNorm, ln1, ln2: RMSNormW
    let nHeads, nKV, headDim: Int
    let scale: Float

    init(_ wt: TTSWeights, _ p: String, nHeads: Int, nKV: Int, headDim: Int) {
        qProj = QLinear(wt, "\(p).self_attn.q_proj"); kProj = QLinear(wt, "\(p).self_attn.k_proj")
        vProj = QLinear(wt, "\(p).self_attn.v_proj"); oProj = QLinear(wt, "\(p).self_attn.o_proj")
        gate = QLinear(wt, "\(p).mlp.gate_proj"); up = QLinear(wt, "\(p).mlp.up_proj")
        down = QLinear(wt, "\(p).mlp.down_proj")
        qNorm = RMSNormW(wt, "\(p).self_attn.q_norm.weight")
        kNorm = RMSNormW(wt, "\(p).self_attn.k_norm.weight")
        ln1 = RMSNormW(wt, "\(p).input_layernorm.weight")
        ln2 = RMSNormW(wt, "\(p).post_attention_layernorm.weight")
        self.nHeads = nHeads; self.nKV = nKV; self.headDim = headDim
        scale = 1.0 / Float(headDim).squareRoot()
    }

    func callAsFunction(_ x: MLXArray, base: Float,
                        mask: MLXArray?, cache: KV) -> MLXArray {
        let (B, L) = (x.dim(0), x.dim(1))
        var h = ln1(x)
        var q = qProj(h).reshaped([B, L, nHeads, headDim])
        var k = kProj(h).reshaped([B, L, nKV, headDim])
        let vv = vProj(h).reshaped([B, L, nKV, headDim]).transposed(0, 2, 1, 3)
        q = qNorm(q).transposed(0, 2, 1, 3)
        k = kNorm(k).transposed(0, 2, 1, 3)
        // TTS positions are equal on all three axes. Fused half-layout rotation uses the pre-append offset.
        q = MLXFast.RoPE(q, dimensions: headDim, traditional: false, base: base, scale: 1, offset: cache.offset)
        k = MLXFast.RoPE(k, dimensions: headDim, traditional: false, base: base, scale: 1, offset: cache.offset)
        let (kc, vc) = cache.update(k, vv)
        var o = MLXFast.scaledDotProductAttention(queries: q, keys: kc, values: vc,
                                                  scale: scale, mask: mask)
        o = o.transposed(0, 2, 1, 3).reshaped([B, L, nHeads * headDim])
        h = x + oProj(o)
        let normalized = ln2(h)
        let m = down(silu(gate(normalized)) * up(normalized))
        return h + m
    }
}

// MARK: - configs (from bundle config.json; hardcoded per production target)

struct TalkerSpec {
    static let layers = 28, hidden = 2048, heads = 16, kvHeads = 8, headDim = 128
    static let codecVocab = 3072, textVocab = 151_936
    static let ropeTheta: Float = 1_000_000
    static let numCodeGroups = 16
    // special codec ids
    static let codecPad = 2148, codecBos = 2149, codecEos = 2150
    static let codecThink = 2154, codecNothink = 2155
    static let codecThinkBos = 2156, codecThinkEos = 2157
    // tts text-side special tokens
    static let ttsPad = 151_671, ttsBos = 151_672, ttsEos = 151_673
}

struct PredictorSpec {
    static let layers = 5, hidden = 1024, heads = 16, kvHeads = 8, headDim = 128
    static let vocab = 2048
    static let ropeTheta: Float = 1_000_000
}

// MARK: - talker

final class TTSTalker {
    let wt: TTSWeights
    let blocks: [Block]
    let norm: RMSNormW
    let codecHead: QLinear
    let codecEmbedding: MLXArray   // [3072, 2048] fp16
    // ResizeMLP text_projection: linear1 → act(silu) → linear2 (both biased, quantized)
    let tp1: QLinear, tp2: QLinear

    // code predictor
    let predBlocks: [Block]
    let predNorm: RMSNormW
    let smallToMtp: QLinear
    let predEmbeddings: [MLXArray]  // 15 × [2048v, 2048h]
    let predHeads: [QLinear]               // 15 × (1024 → 2048)

    init(bundleURL: URL) throws {
        let w = try TTSWeights(safetensorsURL: bundleURL.appendingPathComponent("model.safetensors"))
        wt = w
        blocks = (0 ..< TalkerSpec.layers).map {
            Block(w, "talker.model.layers.\($0)",
                  nHeads: TalkerSpec.heads, nKV: TalkerSpec.kvHeads, headDim: TalkerSpec.headDim)
        }
        norm = RMSNormW(wt, "talker.model.norm.weight")
        codecHead = QLinear(wt, "talker.codec_head")
        codecEmbedding = wt.t("talker.model.codec_embedding.weight")
        tp1 = QLinear(wt, "talker.text_projection.linear_fc1")
        tp2 = QLinear(wt, "talker.text_projection.linear_fc2")

        predBlocks = (0 ..< PredictorSpec.layers).map {
            Block(w, "talker.code_predictor.model.layers.\($0)",
                  nHeads: PredictorSpec.heads, nKV: PredictorSpec.kvHeads, headDim: PredictorSpec.headDim)
        }
        predNorm = RMSNormW(wt, "talker.code_predictor.model.norm.weight")
        smallToMtp = QLinear(wt, "talker.code_predictor.small_to_mtp_projection")
        predEmbeddings = (0 ..< TalkerSpec.numCodeGroups - 1).map {
            w.t("talker.code_predictor.model.codec_embedding.\($0).weight")
        }
        predHeads = (0 ..< TalkerSpec.numCodeGroups - 1).map {
            QLinear(w, "talker.code_predictor.lm_head.\($0)")
        }
    }

    func embedText(_ ids: [Int]) throws -> MLXArray {
        textProject(try wt.textRows(ids))
    }
    func textProject(_ x: MLXArray) -> MLXArray { tp2(silu(tp1(x))) }
    func embedCodec(_ ids: [Int]) -> MLXArray {
        codecEmbedding[MLXArray(ids.map { Int32($0) })].expandedDimensions(axis: 0)
    }

    func makeCache() -> [KV] { (0 ..< blocks.count).map { _ in KV() } }
    func makePredCache() -> [KV] { (0 ..< predBlocks.count).map { _ in KV() } }

    /// Talker forward. Returns (codebook-0 logits [1, L, 3072], hidden [1, L, 2048]).
    func forward(_ embeds: MLXArray, cache: [KV]) -> (MLXArray, MLXArray) {
        let L = embeds.dim(1)
        let mask: MLXArray? = L > 1
            ? MLXNN.MultiHeadAttention.createAdditiveCausalMask(L).asType(embeds.dtype)
            : nil
        var x = embeds
        for (i, b) in blocks.enumerated() { x = b(x, base: TalkerSpec.ropeTheta, mask: mask, cache: cache[i]) }
        x = norm(x)
        return (codecHead(x), x)
    }

    /// Code-predictor: given last talker hidden + sampled c0, produce codebooks 1..15.
    /// IT-1225-VOICE17. Keep residual IDs on the GPU through all 15 prediction steps,
    /// then read the codebooks together instead of synchronizing once per residual.
    func predictCodes(hidden: MLXArray, c0: Int,
                      sample: (MLXArray) -> MLXArray) -> MLXArray {
        let cache = makePredCache()
        var tokens = [MLXArray([Int32(c0)])]
        var input: MLXArray = concatenated(
            [hidden, embedCodec([c0])], axis: 1)               // [1, 2, 2048]
        for step in 0 ..< (TalkerSpec.numCodeGroups - 1) {
            if step > 0 {
                let e = predEmbeddings[step - 1][tokens[step]]
                input = e.expandedDimensions(axis: 0)          // [1, 1, 2048]
            }
            var x = smallToMtp(input)                          // [1, n, 1024]
            let L = x.dim(1)
            let mask: MLXArray? = L > 1
                ? MLXNN.MultiHeadAttention.createAdditiveCausalMask(L).asType(x.dtype)
                : nil
            for (i, b) in predBlocks.enumerated() { x = b(x, base: PredictorSpec.ropeTheta, mask: mask, cache: cache[i]) }
            x = predNorm(x)
            let logits = predHeads[step](x[0..., (x.dim(1) - 1)..., 0...])  // [1,1,2048]
            tokens.append(sample(logits).asType(.int32).reshaped([1]))
        }
        // IT-1225-PROSODY. Let TTSSession check evaluation before any host readback.
        return concatenated(tokens)
    }
}

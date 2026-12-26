// Adapted from RumiLabs/Qwen3-TTS-12Hz-1.7B-CustomVoice-MLX-4bit, swift/TTSVocoder.swift
// Revision 88cc8bd5a202c7f2c2fbb486a75e636da1007714 (Apache-2.0, see LICENSE-CustomVoice.txt).
// IT-1225-VOICE17. Internal-only, pinned unsharded weights, cancellable streaming, caller-managed chunking.
// TTSVocoder.swift — Qwen3-TTS Code2Wav decoder (MLX-Swift port, FP16 mandatory).
//
// Faithful port of mlx_audio qwen3_tts speech_tokenizer DECODER path (batch mode):
//   codes (1,16,T) → SplitRVQ dequantize → pre_conv → 8L transformer (h512, MHA16×64,
//   RoPE θ1e4, LayerScale) → 2× [transposeConv(k=s=2) + ConvNeXt(1024)] →
//   [initConv 1024→1536 k7 | 4× DecoderBlock(rates 8,5,4,3; snake → transposeConv
//   k=2r,s=r trim r → 3 residual units d=1,3,9) | snake | conv→1 k7] → clip(±1).
// Total upsample 2·2·8·5·4·3 = 1920 → 24 kHz @ 12.5 Hz frames.
//
// Phase 0 constraint: weights FP16; INT8 was rejected (structured drift).
// Codebooks ship as cluster_usage + embedding_sum; embed = sum / clip(usage, 1e-5).

import Foundation
import MLX
import MLXNN

final class TTSVocoder {
    let W: [String: MLXArray]
    let upsampleRates = [8, 5, 4, 3]
    let upsamplingRatios = [2, 2]
    let totalUpsample = 1920
    let sampleRate = 24_000
    let nQ = 16, nQSemantic = 1
    let tHeads = 16, tHeadDim = 64, tLayers = 8
    let layerScaleInit: Float = 0.01

    // IT-1225-PROSODY (AssistantCore/CallStream.swift). Every decoder layer keeps the
    // same history as one uninterrupted decode. One actor, one reply, no cross-turn state.
    private let window = 72  // speech_tokenizer/config.json, decoder_config.sliding_window
    private var left: [String: MLXArray] = [:]
    private var position = 0
    func reset() {
        position = 0
        left.removeAll(keepingCapacity: true)
    }

    // precomputed codebook embeds: [16][2048, 256]
    var embeds: [MLXArray] = []

    init(speechTokenizerURL: URL) throws {
        let raw = try MLX.loadArrays(url: speechTokenizerURL.appendingPathComponent("model.safetensors"))
        // Replicate the reference sanitize: bundle stores PyTorch conv layouts.
        // MLX wants (out, K, in); PyTorch conv1d is (out, in, K), transpose-conv is
        // (in, out, K). Heuristic from check_array_shape_qwen3 (kernel dims <= 64).
        func isMLXFormat(_ v: MLXArray) -> Bool {
            guard v.ndim == 3 else { return false }
            let (d2, d3) = (v.dim(1), v.dim(2))
            if d2 == 1 { return d3 > 64 }
            if d3 == 1 { return d2 <= 64 }
            return d2 < d3
        }
        var fixed: [String: MLXArray] = [:]
        for (k, v) in raw {
            var t = v
            let isTConv = (k.contains("upsample") && k.contains(".0.conv.weight"))
                || (k.contains("decoder.decoder") && k.contains("block.1.conv.weight"))
            if isTConv, v.ndim == 3 {
                t = isMLXFormat(v) ? v : v.transposed(1, 2, 0)
            } else if (k.contains("conv.weight") || k.contains("_proj.weight")), v.ndim == 3 {
                t = isMLXFormat(v) ? v : v.transposed(0, 2, 1)
            }
            fixed[k] = t
        }
        eval(Array(fixed.values))   // materialize (mmap-lazy otherwise)
        W = fixed
        func embed(_ p: String) -> MLXArray {
            let sum = W[p + ".embedding_sum"]!.asType(.float32)
            let usage = W[p + ".cluster_usage"]!.asType(.float32)
            return (sum / maximum(usage.expandedDimensions(axis: 1), 1e-5)).asType(sum.dtype)
        }
        embeds.append(embed("decoder.quantizer.rvq_first.vq.layers.0._codebook"))
        for i in 0 ..< (nQ - nQSemantic) {
            embeds.append(embed("decoder.quantizer.rvq_rest.vq.layers.\(i)._codebook"))
        }
    }

    func w(_ k: String) -> MLXArray { W[k]! }
    func linear(_ x: MLXArray, _ p: String, bias: Bool = true) -> MLXArray {
        var y = matmul(x, w(p + ".weight").transposed())
        if bias, let b = W[p + ".bias"] { y = y + b }
        return y
    }
    /// causal conv: left-pad (k-1)*dilation, weight [out, k, in/groups]
    func causalConv(_ x: MLXArray, _ p: String, dilation: Int = 1, groups: Int = 1) -> MLXArray {
        let weight = w(p + ".weight")
        let k = weight.dim(1)
        let pad = (k - 1) * dilation
        var h = x
        if pad > 0 {
            if let prior = left[p] {
                h = concatenated([prior, x], axis: 1)
            } else {
                h = padded(x, widths: [IntOrPair(0), IntOrPair((pad, 0)), IntOrPair(0)])
            }
            left[p] = h[0..., (h.dim(1) - pad)..., 0...].contiguous()
        }
        h = conv1d(h, weight, stride: 1, padding: 0, dilation: dilation, groups: groups)
        if let b = W[p + ".bias"] { h = h + b }
        return h
    }
    /// Overlap-add the transposed convolution's right tail before applying bias once.
    func causalTConv(_ x: MLXArray, _ p: String, stride: Int) -> MLXArray {
        let weight = w(p + ".weight")
        let k = weight.dim(1)
        var h = convTransposed1d(x, weight, stride: stride, padding: 0)
        let trim = k - stride
        if trim > 0 {
            let limit = h.dim(1) - trim
            let previous = left[p]
            left[p] = h[0..., limit..., 0...].contiguous()
            h = h[0..., 0..<limit, 0...]
            if let previous {
                let join = h[0..., 0..<trim, 0...] + previous
                h = limit == trim ? join : concatenated([join, h[0..., trim..., 0...]], axis: 1)
            }
        }
        if let b = W[p + ".bias"] { h = h + b }
        return h
    }
    func snake(_ x: MLXArray, _ p: String) -> MLXArray {
        let a = exp(w(p + ".alpha")), b = exp(w(p + ".beta"))
        let s = sin(x * a)
        return x + (1.0 / (b + 1e-9)) * s * s
    }
    func rmsNorm(_ x: MLXArray, _ key: String, eps: Float = 1e-5) -> MLXArray {
        MLXFast.rmsNorm(x, weight: w(key), eps: eps)
    }
    func layerNorm(_ x: MLXArray, _ p: String) -> MLXArray {
        MLXFast.layerNorm(x, weight: w(p + ".weight"), bias: w(p + ".bias"), eps: 1e-6)
    }

    func convNeXt(_ x: MLXArray, _ p: String) -> MLXArray {
        var h = causalConv(x, p + ".dwconv.conv", groups: x.dim(2))
        h = layerNorm(h, p + ".norm")
        h = linear(h, p + ".pwconv1")
        h = gelu(h)
        h = linear(h, p + ".pwconv2")
        return x + w(p + ".gamma") * h
    }

    func residualUnit(_ x: MLXArray, _ p: String, dilation: Int) -> MLXArray {
        var h = snake(x, p + ".act1")
        h = causalConv(h, p + ".conv1.conv", dilation: dilation)
        h = snake(h, p + ".act2")
        h = causalConv(h, p + ".conv2.conv")
        return x + h
    }

    func transformer(_ x: MLXArray) -> MLXArray {
        var h = linear(x, "decoder.pre_transformer.input_proj")
        let L = h.dim(1)
        let past = min(position, window - 1)
        let width = past + L
        var weights = [Float](repeating: -Float.infinity, count: L * width)
        for row in 0..<L {
            let end = past + row
            for col in max(0, end + 1 - window)...end { weights[row * width + col] = 0 }
        }
        let mask = MLXArray(weights, [L, width]).asType(h.dtype)
        let scale = 1.0 / Float(tHeadDim).squareRoot()
        for i in 0 ..< tLayers {
            let p = "decoder.pre_transformer.layers.\(i)"
            var a = rmsNorm(h, p + ".input_layernorm.weight")
            let B = a.dim(0)
            var q = linear(a, p + ".self_attn.q_proj", bias: false)
                .reshaped([B, L, tHeads, tHeadDim]).transposed(0, 2, 1, 3)
            var k = linear(a, p + ".self_attn.k_proj", bias: false)
                .reshaped([B, L, tHeads, tHeadDim]).transposed(0, 2, 1, 3)
            var v = linear(a, p + ".self_attn.v_proj", bias: false)
                .reshaped([B, L, tHeads, tHeadDim]).transposed(0, 2, 1, 3)
            q = MLXFast.RoPE(q, dimensions: tHeadDim, traditional: false, base: 10_000, scale: 1, offset: position)
            k = MLXFast.RoPE(k, dimensions: tHeadDim, traditional: false, base: 10_000, scale: 1, offset: position)
            if let oldK = left[p + ".k"], let oldV = left[p + ".v"] {
                k = concatenated([oldK, k], axis: 2)
                v = concatenated([oldV, v], axis: 2)
            }
            let start = max(0, width - window + 1)
            left[p + ".k"] = k[0..., 0..., start..., 0...].contiguous()
            left[p + ".v"] = v[0..., 0..., start..., 0...].contiguous()
            var o = MLXFast.scaledDotProductAttention(queries: q, keys: k, values: v,
                                                      scale: scale, mask: mask)
            o = o.transposed(0, 2, 1, 3).reshaped([B, L, tHeads * tHeadDim])
            o = linear(o, p + ".self_attn.o_proj", bias: false)
            h = h + w(p + ".self_attn_layer_scale.scale") * o
            a = rmsNorm(h, p + ".post_attention_layernorm.weight")
            let m = linear(silu(linear(a, p + ".mlp.gate_proj", bias: false)) *
                           linear(a, p + ".mlp.up_proj", bias: false),
                           p + ".mlp.down_proj", bias: false)
            h = h + w(p + ".mlp_layer_scale.scale") * m
        }
        position += L
        h = rmsNorm(h, "decoder.pre_transformer.norm.weight")
        return linear(h, "decoder.pre_transformer.output_proj")
    }

    /// 1x1 conv weights in the bundle keep PyTorch layout (out, in, 1); MLX wants
    /// (out, k=1, in). Normalize on access.
    func proj1x1(_ key: String) -> MLXArray {
        let v = w(key)
        return v.dim(2) == 1 && v.dim(1) != 1 ? v.transposed(0, 2, 1) : v
    }

    /// Dequantize: codes [1, 16, T] → hidden [1, T, 512]
    func dequantize(_ codes: MLXArray) -> MLXArray {
        // semantic (book 0)
        var sem = embeds[0][codes[0..., 0, 0...].squeezed(axis: 0)]        // [T, 256]
        sem = sem.expandedDimensions(axis: 0)                              // [1, T, 256]
        var out = conv1d(sem, w("decoder.quantizer.rvq_first.output_proj.weight"),
                         stride: 1, padding: 0)                            // 1x1 conv → [1, T, 512]
        // acoustic (books 1..15): sum in 256-d, then project
        var ac: MLXArray? = nil
        for i in 1 ..< nQ {
            let e = embeds[i][codes[0..., i, 0...].squeezed(axis: 0)].expandedDimensions(axis: 0)
            ac = ac == nil ? e : ac! + e
        }
        out = out + conv1d(ac!, w("decoder.quantizer.rvq_rest.output_proj.weight"),
                           stride: 1, padding: 0)
        return out
    }

    /// codes [1, 16, T] → waveform [samples] (Float32, 24 kHz)
    func decode(_ codes: MLXArray) -> MLXArray {
        var h = dequantize(codes)                                   // [1, T, 512]
        h = causalConv(h, "decoder.pre_conv.conv")                  // [1, T, 1024]
        h = transformer(h)                                          // [1, T, 1024]
        for (i, f) in upsamplingRatios.enumerated() {
            h = causalTConv(h, "decoder.upsample.\(i).0.conv", stride: f)
            h = convNeXt(h, "decoder.upsample.\(i).1")
        }
        h = causalConv(h, "decoder.decoder.0.conv")                 // init conv → 1536
        for (bi, rate) in upsampleRates.enumerated() {
            let p = "decoder.decoder.\(bi + 1).block"
            h = snake(h, p + ".0")
            h = causalTConv(h, p + ".1.conv", stride: rate)
            h = residualUnit(h, p + ".2", dilation: 1)
            h = residualUnit(h, p + ".3", dilation: 3)
            h = residualUnit(h, p + ".4", dilation: 9)
        }
        h = snake(h, "decoder.decoder.5")
        h = causalConv(h, "decoder.decoder.6.conv")                 // → [1, S, 1]
        let wave = clip(h[0, 0..., 0].asType(.float32), min: -1.0, max: 1.0)
        eval([wave] + Array(left.values))
        return wave
    }
}

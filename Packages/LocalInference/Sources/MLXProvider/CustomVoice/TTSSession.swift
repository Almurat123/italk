// Adapted from RumiLabs/Qwen3-TTS-12Hz-1.7B-CustomVoice-MLX-4bit, swift/TTSSession.swift
// Revision 88cc8bd5a202c7f2c2fbb486a75e636da1007714 (Apache-2.0, see LICENSE-CustomVoice.txt).
// IT-1225-VOICE17. Internal-only, pinned unsharded weights, cancellable streaming, caller-managed chunking.
// TTSSession.swift — CustomVoice prompt assembly + AR generation loop.
// Faithful port of qwen3_tts.py _prepare_generation_inputs + _generate_with_instruct
// (CustomVoice flow: speaker preset + optional emotion instruct).

import Foundation
import MLX

struct TTSSession {
    let talker: TTSTalker
    /// speaker id from config (aiden = 2861), language id (english = 2050)
    var speakerId = 2861
    var languageId: Int? = 2050

    init(talker: TTSTalker) { self.talker = talker }

    struct Prompt {
        let inputEmbeds: MLXArray        // [1, L, 2048]
        let ttsPad: MLXArray             // [1, 1, 2048]
    }

    /// Mirrors _prepare_generation_inputs (speaker preset, no voice cloning).
    /// `textIds`: tokenized "<|im_start|>assistant\n{text}<|im_end|>\n<|im_start|>assistant\n"
    /// `instructIds`: tokenized "<|im_start|>user\n{instruct}<|im_end|>\n" or nil
    func buildPrompt(textIds: [Int], instructIds: [Int]?) throws -> Prompt {
        let textEmbed = try talker.embedText(textIds)                       // [1, n, 2048]
        let ttsEmbeds = try talker.embedText([TalkerSpec.ttsBos, TalkerSpec.ttsEos, TalkerSpec.ttsPad])
        let ttsBos = ttsEmbeds[0..., 0 ..< 1, 0...]
        let ttsEos = ttsEmbeds[0..., 1 ..< 2, 0...]
        let ttsPad = ttsEmbeds[0..., 2 ..< 3, 0...]

        // codec prefill (think branch when language id present)
        var prefill: [Int]
        if let lang = languageId {
            prefill = [TalkerSpec.codecThink, TalkerSpec.codecThinkBos, lang, TalkerSpec.codecThinkEos]
        } else {
            prefill = [TalkerSpec.codecNothink, TalkerSpec.codecThinkBos, TalkerSpec.codecThinkEos]
        }
        var codecEmbed = talker.embedCodec(prefill)                     // [1, p, 2048]
        let speakerEmbed = talker.embedCodec([speakerId])               // [1, 1, 2048]
        let suffix = talker.embedCodec([TalkerSpec.codecPad, TalkerSpec.codecBos])
        codecEmbed = concatenated([codecEmbed, speakerEmbed, suffix], axis: 1)

        // role embed = first 3 text tokens (<|im_start|>assistant\n)
        let roleEmbed = textEmbed[0..., 0 ..< 3, 0...]

        // pad*(codecLen-2) + ttsBos, summed with codec[: -1]
        let padCount = codecEmbed.dim(1) - 2
        let pads = broadcast(ttsPad, to: [1, padCount, ttsPad.dim(2)])
        var combined = concatenated([pads, ttsBos], axis: 1)
        combined = combined + codecEmbed[0..., 0 ..< (codecEmbed.dim(1) - 1), 0...]

        var inputEmbeds: MLXArray
        if let ins = instructIds {
            let instructEmbed = try talker.embedText(ins)
            inputEmbeds = concatenated([instructEmbed, roleEmbed, combined], axis: 1)
        } else {
            inputEmbeds = concatenated([roleEmbed, combined], axis: 1)
        }

        // IT-1225-VOICE17. Complete-phrase prefill as in mlx-audio CustomVoice. Pair each
        // text embedding (including EOS) with codec pad, then start audio at a separate position.
        let words = textEmbed[0..., 3 ..< (textEmbed.dim(1) - 5), 0...]
        let speech = concatenated([words, ttsEos], axis: 1) + suffix[0..., 0 ..< 1, 0...]
        let start = ttsPad + suffix[0..., 1..., 0...]
        return Prompt(inputEmbeds: concatenated([inputEmbeds, speech, start], axis: 1), ttsPad: ttsPad)
    }

}

extension TTSSession {
    /// Production sampled decode — mirrors _sample_token: suppress → repetition
    /// penalty (c0 only) → top_k → top_p → EOS-logit restore → categorical.
    /// Use the checkpoint's generation_config.json sampling parameters.
    /// `onFrame` (streaming): called with each generated 16-codebook frame as soon
    /// as it's sampled — the caller may interleave vocoding/playback; talker and
    /// vocoder share the GPU sequentially so this costs nothing extra.
    func generateSampled(prompt: Prompt, errors: MLX.ErrorBox, maxTokens: Int = 2048,
                                temperature: Float = 0.9, topK: Int = 50,
                                topP: Float = 1.0, repetitionPenalty: Float = 1.05,
                                progress: ((Int) -> Void)? = nil,
                                onFrame: ([Int]) throws -> Void) throws -> Int {
        let eos = TalkerSpec.codecEos
        let suppress = ((TalkerSpec.codecVocab - 1024) ..< TalkerSpec.codecVocab).filter { $0 != eos }
        let suppressIdx = MLXArray(suppress.map { Int32($0) })

        func sample(_ raw: MLXArray, applyPenalty: Bool, history: Set<Int>,
                    eosId: Int?) -> MLXArray {
            let logits = raw.asType(.float32)            // [1,1,V]
            if applyPenalty {
                logits[0..., 0..., suppressIdx] = MLXArray(-Float.infinity)
                if !history.isEmpty, repetitionPenalty != 1.0 {
                    let ids = MLXArray(history.map { Int32($0) })
                    let sel = logits[0..., 0..., ids]
                    logits[0..., 0..., ids] = MLX.where(sel .< 0, sel * repetitionPenalty, sel / repetitionPenalty)
                }
            }
            if temperature <= 0 { return logits.argMax(axis: -1) }
            let eosLogit = eosId.map { logits[0..., 0..., $0 ..< ($0 + 1)] }
            var l = logits.squeezed(axes: [0, 1])        // [V]
            if topK > 0 && topK < l.dim(0) {
                let kth = sorted(l)[l.dim(0) - topK]     // ascending sort
                l = MLX.where(l .< kth, MLXArray(-Float.infinity), l)
            }
            if topP > 0 && topP < 1 {
                let sortedIdx = argSort(l)               // ascending
                let probs = softmax(l, axis: -1)
                let sortedProbs = probs[sortedIdx]
                let cum = cumsum(sortedProbs, axis: -1)
                // zero out tokens whose suffix mass exceeds topP (keep top tail)
                let keep = cum .> (1.0 - topP)
                let maskArr = MLXArray.zeros([l.dim(0)]).asType(.bool)
                maskArr[sortedIdx] = keep
                l = MLX.where(maskArr, l, MLXArray(-Float.infinity))
            }
            if let e = eosLogit, let id = eosId {
                l[id ..< (id + 1)] = e.squeezed(axes: [0, 1])
            }
            let tok = MLXRandom.categorical(l.expandedDimensions(axis: 0) / temperature)
            return tok
        }

        let cache = talker.makeCache()
        var inputEmbeds = prompt.inputEmbeds
        var generated = 0
        // IT-1225-PROSODY (AssistantCore/CallStream.swift). Match mlx-audio _sample_token.
        // Penalize only recent codec IDs so earlier vowel and pitch codes can recur naturally.
        var recentCodes = [Int]()
        recentCodes.reserveCapacity(64)

        for step in 0 ..< maxTokens {
            try Task.checkCancellation()
            let (logitsAll, hiddenAll) = talker.forward(inputEmbeds, cache: cache)
            let last = logitsAll[0..., (logitsAll.dim(1) - 1)..., 0...]
            // IT-1225-PROSODY. MLX.withError defers throwing until the closure returns.
            // A failed evaluation must never reach item() or asArray() with no backing buffer.
            let semantic = sample(last, applyPenalty: true, history: Set(recentCodes), eosId: TalkerSpec.codecEos)
            semantic.eval()
            try errors.check()
            let c0 = semantic.item(Int.self)
            if c0 == eos { break }
            let hidden = hiddenAll[0..., (hiddenAll.dim(1) - 1)..., 0...]
            let residuals = talker.predictCodes(hidden: hidden, c0: c0) { lg in
                sample(lg, applyPenalty: false, history: [], eosId: nil)
            }
            residuals.eval()
            try errors.check()
            let codes = residuals.asArray(Int32.self).map(Int.init)
            generated += 1
            try onFrame(codes)
            if recentCodes.count == 64 { recentCodes.removeFirst() }
            recentCodes.append(c0)
            var codecE = talker.embedCodec([codes[0]])
            for (i, c) in codes[1...].enumerated() {
                codecE = codecE + talker.predEmbeddings[i][MLXArray([Int32(c)])].expandedDimensions(axis: 0)
            }
            inputEmbeds = prompt.ttsPad + codecE
            // IT-1225-PLAYOUT. Let the next forward consume the embedding on-device,
            // without a per-frame host synchronization or eviction of the allocator pool.
            progress?(step)
        }
        return generated
    }
}

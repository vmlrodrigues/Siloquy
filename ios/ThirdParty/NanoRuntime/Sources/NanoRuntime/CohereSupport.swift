// Siloquy adaptation of FluidAudio ModelNames.swift and AsrTypes.swift.
// Apache-2.0. Only Cohere names and the two timing structs are retained.
import Foundation
public enum Repo: String, Sendable {
    case cohereTranscribeCoreml = "FluidInference/cohere-transcribe-03-2026-coreml/q8"
    case cohereTranscribe2NanoCoreml = "FluidInference/cohere-transcribe-2.0-nano-coreml/q8"
    case cohereTranscribe2Coreml = "FluidInference/cohere-transcribe-2.0-coreml/f16"
}
public enum ModelNames {
    public enum CohereTranscribe {
        public static let encoder = "cohere_encoder"
        /// 2.0 repos only: the encoder with two extra outputs, the block states
        /// the word timestamp and word boundary heads read
        /// (`word_timestamp_states`, `word_boundary_states`). Its
        /// `hidden_states` output is identical to `cohere_encoder`'s, so the
        /// pipeline decodes from either.
        public static let encoderV2 = "cohere_encoder_v2"
        /// 2.0 repos only: `cohere_encoder_v2` re-exported with the RMSNorm
        /// squares as `x * x` and integer frame counts. The fp16 `pow(x, 2)`
        /// returns 1.0 for small inputs on some Neural Engines (M2 Pro,
        /// macOS 15.6) and made the earlier exports decode garbage there
        /// (#1242). Same outputs, same weights.
        public static let encoderV3 = "cohere_encoder_v3"
        public static let decoderCacheExternal = "cohere_decoder_cache_external"
        public static let decoderCacheExternalV2 = "cohere_decoder_cache_external_v2"
        public static let decoderCacheExternalV3 = "cohere_decoder_cache_external_v3"
        /// 2.0 repos only: the v3 decoder re-exported with `x * x` squares (#1242).
        public static let decoderCacheExternalV4 = "cohere_decoder_cache_external_v4"
        /// 2.0 repos only: the v4 decoder step with the cross-attention K/V as
        /// inputs (`cross_k_N` / `cross_v_N`) instead of projected from
        /// `encoder_hidden_states` on every step (#1237).
        public static let decoderCacheExternalV5 = "cohere_decoder_cache_external_v5"
        /// 2.0 Nano `q8` only: the v5 decoder with per-channel INT8 weights in
        /// every matrix (half the download; same interface and inputs, #1237).
        public static let decoderCacheExternalV5Int8 = "cohere_decoder_cache_external_v5_int8"
        /// 2.0 repos only: each decoder layer's cross-attention K/V for one
        /// window's encoder states, computed once per window for the v5 decoder (#1237).
        public static let crossKV = "cohere_cross_kv"
        /// 2.0 repos only: the FP32 word timestamp (CTC, 80 ms) and word
        /// boundary (10 ms) heads. See Documentation/ASR/Cohere.md, "Word timestamps".
        public static let alignmentHead = "cohere_alignment_head"
        public static let vocab = "vocab.json"
        /// 2.0 repos only: the upstream `alignment_tokenizer/tokenizer.json`
        /// (BPE over casefolded text, 14,965 CTC classes with the blank last).
        public static let alignmentTokenizer = "alignment_tokenizer.json"

        public static let encoderCompiledFile = encoder + ".mlmodelc"
        public static let encoderV2CompiledFile = encoderV2 + ".mlmodelc"
        public static let encoderV3CompiledFile = encoderV3 + ".mlmodelc"
        public static let decoderCacheExternalCompiledFile = decoderCacheExternal + ".mlmodelc"
        public static let decoderCacheExternalV2CompiledFile = decoderCacheExternalV2 + ".mlmodelc"
        public static let decoderCacheExternalV3CompiledFile = decoderCacheExternalV3 + ".mlmodelc"
        public static let decoderCacheExternalV4CompiledFile = decoderCacheExternalV4 + ".mlmodelc"
        public static let decoderCacheExternalV5CompiledFile = decoderCacheExternalV5 + ".mlmodelc"
        public static let decoderCacheExternalV5Int8CompiledFile = decoderCacheExternalV5Int8 + ".mlmodelc"
        public static let crossKVCompiledFile = crossKV + ".mlmodelc"
        public static let alignmentHeadCompiledFile = alignmentHead + ".mlmodelc"

        /// Default required set — ships the 256-slot static v3 decoder.
        public static let requiredModels: Set<String> = [
            encoderCompiledFile,
            decoderCacheExternalV3CompiledFile,
            vocab,
        ]

        /// Cohere Transcribe 2.0 and 2.0 Nano: the `x * x` encoder that also
        /// returns the alignment states, the v5 decoder with its cross-attention
        /// K/V model, and the word timestamp heads with their tokenizer
        /// (#1237, #1242). `CoherePipeline.loadModels` falls back to the
        /// earlier files when these are absent.
        public static let requiredModelsWithWordTimestamps: Set<String> = [
            encoderV3CompiledFile,
            decoderCacheExternalV5CompiledFile,
            crossKVCompiledFile,
            vocab,
            alignmentHeadCompiledFile,
            alignmentTokenizer,
        ]

        /// Cohere Transcribe 2.0 Nano `q8`: `requiredModelsWithWordTimestamps`
        /// with the INT8 v5 decoder in place of the FP16 one (#1237).
        public static let requiredModelsNanoWithWordTimestamps: Set<String> =
            requiredModelsWithWordTimestamps
            .subtracting([decoderCacheExternalV5CompiledFile])
            .union([decoderCacheExternalV5Int8CompiledFile])

        /// 108-slot static v2 decoder set (pre-v3).
        public static let requiredModelsV2: Set<String> = [
            encoderCompiledFile,
            decoderCacheExternalV2CompiledFile,
            vocab,
        ]

        /// Legacy set using the FP16 dynamic decoder (pre-v2). Retained so
        /// callers that want the older decoder can opt in explicitly.
        public static let requiredModelsLegacy: Set<String> = [
            encoderCompiledFile,
            decoderCacheExternalCompiledFile,
            vocab,
        ]
    }
}
public struct TokenTiming: Codable, Sendable {
    public let token: String
    public let tokenId: Int
    public let startTime: TimeInterval
    public let endTime: TimeInterval
    public let confidence: Float

    public init(
        token: String, tokenId: Int, startTime: TimeInterval, endTime: TimeInterval,
        confidence: Float
    ) {
        self.token = token
        self.tokenId = tokenId
        self.startTime = startTime
        self.endTime = endTime
        self.confidence = confidence
    }
}
public struct WordTiming: Codable, Sendable {
    public let word: String
    public let startTime: TimeInterval
    public let endTime: TimeInterval

    public init(word: String, startTime: TimeInterval, endTime: TimeInterval) {
        self.word = word
        self.startTime = startTime
        self.endTime = endTime
    }
}

import Foundation
import llama

/// Thin Swift wrappers over the llama.h C API used by Ghost Milk.
/// Pointers here are raw; the safe, serial-access layer lives in GhostEngine.

enum LlamaBridgeError: LocalizedError {
    case modelNotFound
    case loadFailed(String)
    case contextFailed
    case decodeFailed(Int32)
    case tokenizeFailed

    var errorDescription: String? {
        switch self {
        case .modelNotFound: return "Model file not found"
        case .loadFailed(let reason): return "Model load failed: " + reason
        case .contextFailed: return "Failed to create llama context"
        case .decodeFailed(let code): return "llama_decode failed with code " + String(code)
        case .tokenizeFailed: return "Tokenization failed"
        }
    }
}

// MARK: - Param builders

enum LlamaParamBuilder {
    static func modelParams(lazyMode: llama_lazy_mode, loadMTP: Bool) -> llama_model_params {
        var p = llama_model_default_params()
        p.n_gpu_layers = -1            // everything on Metal
        p.load_mtp = loadMTP
        p.lazy_mode = lazyMode         // the residency lever
        return p
    }

    static func contextParams(nCtx: Int32, threads: Int32, isMTP: Bool, nSeqMax: Int32) -> llama_context_params {
        var p = llama_context_default_params()
        p.n_ctx = UInt32(nCtx)
        p.n_batch = 2048
        p.n_ubatch = 512
        p.n_seq_max = UInt32(nSeqMax)
        p.n_rs_seq = 8                 // recurrent-state snapshots for rollback on hybrid models
        p.n_threads = threads
        p.n_threads_batch = threads
        p.ctx_type = isMTP ? LLAMA_CONTEXT_TYPE_MTP : LLAMA_CONTEXT_TYPE_DEFAULT
        p.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED
        p.type_k = GGML_TYPE_Q4_0      // q4 KV cache is mandatory per design
        p.type_v = GGML_TYPE_Q4_0
        p.embeddings = !isMTP          // main ctx carries the state embedding for MTP drafting
        return p
    }
}

// MARK: - Tokenization

enum LlamaTokens {
    static func tokenize(vocab: OpaquePointer, text: String, special: Bool = false) throws -> [llama_token] {
        let utf8 = Array(text.utf8CString)
        let count = utf8.count - 1
        var tokens = [llama_token](repeating: 0, count: count + 8)
        let n = llama_tokenize(vocab, utf8, Int32(count), &tokens, Int32(tokens.count), false, special)
        guard n >= 0 else { throw LlamaBridgeError.tokenizeFailed }
        if n > Int32(tokens.count) {
            tokens = [llama_token](repeating: 0, count: Int(n))
            let n2 = llama_tokenize(vocab, utf8, Int32(count), &tokens, n, false, special)
            guard n2 >= 0 else { throw LlamaBridgeError.tokenizeFailed }
            return Array(tokens.prefix(Int(n2)))
        }
        return Array(tokens.prefix(Int(n)))
    }

    static func detokenize(vocab: OpaquePointer, token: llama_token) -> String {
        var buffer = [CChar](repeating: 0, count: 256)
        let n = llama_token_to_piece(vocab, token, &buffer, 256, 0, true)
        if n > 0 { return String(cString: buffer) }
        if n == -1 { // buffer too small, retry big
            var big = [CChar](repeating: 0, count: 4096)
            let n2 = llama_token_to_piece(vocab, token, &big, 4096, 0, true)
            if n2 > 0 { return String(cString: big) }
        }
        return ""
    }
}

// MARK: - Decoding

enum LlamaDecode {
    /// Prefill/decode a chunk of tokens (positions tracked automatically).
    static func decodeTokens(context: OpaquePointer, tokens: [llama_token]) throws {
        guard !tokens.isEmpty else { return }
        var buffer = tokens
        let batch = llama_batch_get_one(&buffer, Int32(buffer.count))
        let rc = llama_decode(context, batch)
        guard rc == 0 else { throw LlamaBridgeError.decodeFailed(rc) }
    }
}

// MARK: - Samplers

final class RawSampler {
    let pointer: UnsafeMutablePointer<llama_sampler>

    init(temperature: Double, minP: Double, seed: UInt32) {
        var params = llama_sampler_chain_default_params()
        params.no_perf = true
        pointer = llama_sampler_chain_init(params)
        if temperature <= 0.001 {
            llama_sampler_chain_add(pointer, llama_sampler_init_greedy())
        } else {
            llama_sampler_chain_add(pointer, llama_sampler_init_temp(Float(temperature)))
            llama_sampler_chain_add(pointer, llama_sampler_init_top_p(0.95, 1))
            llama_sampler_chain_add(pointer, llama_sampler_init_min_p(Float(minP), 1))
            llama_sampler_chain_add(pointer, llama_sampler_init_dist(seed))
        }
    }

    deinit { llama_sampler_free(pointer) }

    func sample(context: OpaquePointer, logitsIndex: Int32) -> llama_token {
        llama_sampler_sample(pointer, context, logitsIndex)
    }
}

// MARK: - Sequence state (Warm Start + branching + rollback)

enum LlamaState {
    static func saveSeq(context: OpaquePointer, seq: Int32, tokens: [llama_token], fileURL: URL) -> Bool {
        var buffer = tokens
        return llama_state_seq_save_file(context, fileURL.path, seq, &buffer, tokens.count) != 0
    }

    static func loadSeq(context: OpaquePointer, destSeq: Int32, fileURL: URL) -> [llama_token] {
        let capacity = 1 << 16
        var tokens = [llama_token](repeating: 0, count: capacity)
        var count: Int = 0
        let ok = llama_state_seq_load_file(context, fileURL.path, destSeq, &tokens, capacity, &count) != 0
        guard ok else { return [] }
        return Array(tokens.prefix(count))
    }

    /// Copy live state of one sequence into another within the same context.
    static func copySeq(context: OpaquePointer, from: Int32, to: Int32) -> Bool {
        let size = llama_state_seq_get_size(context, from)
        guard size > 0, let buffer = malloc(size) else { return false }
        defer { free(buffer) }
        _ = llama_state_seq_get_data(context, buffer.assumingMemoryBound(to: UInt8.self), size, from)
        let written = llama_state_seq_set_data(context, buffer.assumingMemoryBound(to: UInt8.self), size, to)
        return written > 0
    }

    static func removeTokens(context: OpaquePointer, seq: Int32, from: Int32, to: Int32) {
        llama_memory_seq_rm(llama_get_memory(context), seq, from, to)
    }

    static func keep(context: OpaquePointer, seq: Int32) {
        llama_memory_seq_keep(llama_get_memory(context), seq)
    }
}

// MARK: - MTP draft step

enum LlamaMTP {
    struct DraftOutcome {
        var candidate: llama_token
        var proposed: Bool
    }

    /// One MTP draft step: feed (token, state embedding) into the MTP context,
    /// read the greedy candidate for the next position.
    static func draftStep(draft: OpaquePointer, token: llama_token, position: Int32,
                          stateEmbedding: [Float], nEmbd: Int32, nVocab: Int32) -> DraftOutcome {
        guard !stateEmbedding.isEmpty else { return DraftOutcome(candidate: 0, proposed: false) }
        guard let batch = llama_batch_ext_init(draft) else {
            return DraftOutcome(candidate: 0, proposed: false)
        }
        defer { llama_batch_ext_free(batch) }
        let idx = llama_batch_ext_add_token(batch, 0, token)
        guard idx >= 0 else { return DraftOutcome(candidate: 0, proposed: false) }
        var pos = position
        guard llama_batch_ext_set_pos(batch, idx, &pos) else {
            return DraftOutcome(candidate: 0, proposed: false)
        }
        var embd = stateEmbedding
        let stateEmb = llama_embd(data: &embd, n_rows: 1, n_embd: Int(nEmbd))
        guard llama_batch_ext_set_embd_state(batch, idx, stateEmb) else {
            return DraftOutcome(candidate: 0, proposed: false) // context takes no state embedding
        }
        guard llama_batch_ext_set_output_logits(batch, idx, true) else {
            return DraftOutcome(candidate: 0, proposed: false)
        }
        let rc = llama_process(draft, LLAMA_PROCESS_TYPE_DECODE, batch)
        guard rc == 0, let logits = llama_get_logits_ith(draft, idx) else {
            return DraftOutcome(candidate: 0, proposed: false)
        }
        // Greedy argmax over the draft logits.
        var best: Int32 = 0
        var bestValue: Float = -Float.infinity
        for i in 0..<Int(nVocab) {
            let v = logits[i]
            if v > bestValue { bestValue = v; best = Int32(i) }
        }
        return DraftOutcome(candidate: best, proposed: true)
    }
}


// MARK: - Multimodal (mtmd)

enum LlamaMTMD {
    /// Default media marker string the fork's tokenizer splits on.
    static var mediaMarker: String {
        String(cString: mtmd_default_marker())
    }

    /// A decoded image ready for the vision encoder.
    final class Bitmap {
        let pointer: OpaquePointer

        init?(fromFile ctx: OpaquePointer?, path: String) {
            let opt = mtmd_helper_init_opt_default()
            let wrapper = mtmd_helper_bitmap_init_from_file(ctx, path, false, opt)
            guard let bmp = wrapper.bitmap else { return nil }
            pointer = bmp
        }

        deinit { mtmd_bitmap_free(pointer) }
    }

    /// Loads the vision projector (mmproj) against the loaded text model.
    static func makeContext(mmprojPath: String, model: OpaquePointer, threads: Int32) -> OpaquePointer? {
        var p = mtmd_context_params_default()
        p.use_gpu = true
        p.print_timings = false
        p.warmup = false
        p.n_threads = threads
        p.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED
        p.image_max_tokens = 512       // bound prefill cost on dynamic-resolution vision
        p.batch_max_tokens = 256
        return mtmd_init_from_file(mmprojPath, model, p)
    }

    static func freeContext(_ ctx: OpaquePointer?) {
        guard let ctx else { return }
        mtmd_free(ctx)
    }

    /// Splits the rendered prompt at media markers and interleaves image chunks.
    /// Returns an opaque mtmd_input_chunks handle the caller must free.
    static func tokenizeTextAndImages(ctx: OpaquePointer, vocab: OpaquePointer,
                                      renderedText: String, bitmaps: [Bitmap]) -> OpaquePointer? {
        guard let chunks = mtmd_input_chunks_init() else { return nil }
        var bitmapPointers: [OpaquePointer?] = bitmaps.map { $0.pointer }
        let cString = Array(renderedText.utf8CString)
        var text = mtmd_input_text(
            text: cString,
            text_len: max(0, cString.count - 1),
            add_special: false,
            parse_special: true
        )
        let rc = mtmd_tokenize(ctx, chunks, &text, bitmapPointers, bitmapPointers.count)
        guard rc == 0 else {
            mtmd_input_chunks_free(chunks)
            return nil
        }
        return chunks
    }

    /// Evals all chunks into the llama context (text decodes + image encodes),
    /// leaving logits for the last token available at output index -1.
    /// Returns the llama_decode-style error code (0 on success).
    static func evalChunks(ctx: OpaquePointer, lctx: OpaquePointer, chunks: OpaquePointer,
                           seqId: Int32, nBatch: Int32) -> Int32 {
        var newPast: llama_pos = 0
        return mtmd_helper_eval_chunks(ctx, lctx, chunks, 0, seqId, nBatch, true, &newPast)
    }
}

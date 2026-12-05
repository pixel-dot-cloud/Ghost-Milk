import Foundation
import llama

/// The inference engine. All C-level llama state is touched only on `genQueue`,
/// a serial GCD queue, so the engine never needs a lock and long operations
/// block a GCD thread rather than a Swift-concurrency cooperative thread.
final class GhostEngine: ObservableObject, @unchecked Sendable {
    enum EngineState: String {
        case empty
        case loading
        case ready
        case generating
        case failed
    }

    struct GenerateRequest {
        var systemPrompt: String
        var conversation: Conversation
        var continueInstruction: String?
        var temperature: Double
    }

    struct WarmSave {
        var conversationID: UUID
        var fileName: String
        var tokenCount: Int
        var fingerprint: String
    }

    // MARK: - Published state (main actor)

    @Published var state: EngineState = .empty
    @Published var loadError: String?
    @Published var loadedModelName: String?
    @Published var visionReady = false

    // MARK: - Engine fields (genQueue only)

    private var model: OpaquePointer?
    private var vocab: OpaquePointer?
    private var nEmbd: Int32 = 0
    private var nVocab: Int32 = 0
    private var context: OpaquePointer?
    private var draftContext: OpaquePointer?
    private var mtmdContext: OpaquePointer?
    private var visionFileName: String?
    private var chatTemplate: String?
    private var settings: EngineSettings = .default
    private var modelFileName: String?
    private var activeConversationID: UUID?
    private var processedTokens: [llama_token] = []
    private var lastWarmSave: WarmSave?
    private var backendInitialized = false

    // MTP bookkeeping
    private var mtpDisabled = false
    private var mtpAttempts = 0
    private var mtpAccepts = 0

    private var generationCancelled = false
    private let genQueue = DispatchQueue(label: "ghostmilk.engine", qos: .userInitiated)

    // MARK: - Lifecycle

    func fingerprint(for file: LocalModelFile) -> String {
        file.fileName + "|ctx" + String(settings.contextLength) + "|" + settings.residency.rawValue
    }

    /// Loads a GGUF (the MTP twin embeds the draft head when selected) and
    /// builds the contexts. `visionFile` is the mmproj GGUF, honored only when
    /// the settings toggle is on; if the projector is absent or fails to load,
    /// vision stays off and text chat works exactly as before.
    func load(settings: EngineSettings, modelFile: LocalModelFile, visionFile: LocalModelFile? = nil) async {
        await setMainState(.loading, error: nil)
        let url = StatePaths.modelsDirectory.appendingPathComponent(modelFile.fileName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            await setMainState(.failed, error: "Model file missing: " + modelFile.fileName)
            return
        }

        let mtpEnabled = modelFile.isMTP && !mtpDisabled
        let visionWanted = settings.useVisionProjector

        let outcome = await runOnGenQueue { engine -> String? in
            engine.teardownLocked()
            if !engine.backendInitialized {
                llama_backend_init()
                engine.backendInitialized = true
            }
            engine.settings = settings
            engine.modelFileName = modelFile.fileName
            engine.mtpDisabled = false
            engine.mtpAttempts = 0
            engine.mtpAccepts = 0

            let lazyMode: llama_lazy_mode
            switch settings.residency {
            case .low: lazyMode = LLAMA_LAZY_MODE_ON
            case .medium: lazyMode = LLAMA_LAZY_MODE_AUTO
            case .high: lazyMode = LLAMA_LAZY_MODE_OFF
            }

            let mParams = LlamaParamBuilder.modelParams(lazyMode: lazyMode, loadMTP: mtpEnabled)
            guard let m = llama_model_load_from_file(url.path, mParams) else {
                return "llama_model_load_from_file returned null (PTQ1_0 needs the PrismML fork build)"
            }
            engine.model = m
            engine.vocab = llama_model_get_vocab(m)
            engine.nEmbd = llama_model_n_embd(m)
            engine.nVocab = llama_vocab_n_tokens(engine.vocab)

            let ctxParams = LlamaParamBuilder.contextParams(
                nCtx: Int32(settings.contextLength),
                threads: Int32(settings.threads),
                isMTP: false,
                nSeqMax: 4
            )
            guard let ctx = llama_init_from_model(m, ctxParams) else {
                return "llama_init_from_model returned null"
            }
            engine.context = ctx

            if mtpEnabled {
                var draftParams = LlamaParamBuilder.contextParams(
                    nCtx: 8, threads: Int32(settings.threads), isMTP: true, nSeqMax: 1)
                draftParams.n_batch = 2
                draftParams.n_ubatch = 2
                if let draft = llama_init_from_model(m, draftParams) {
                    engine.draftContext = draft
                }
            }

            // Vision projector: only when the toggle is on and the mmproj file
            // is present. Failure here is soft — text chat continues.
            if visionWanted, let visionFile {
                let mmprojURL = StatePaths.modelsDirectory.appendingPathComponent(visionFile.fileName)
                if FileManager.default.fileExists(atPath: mmprojURL.path) {
                    engine.mtmdContext = LlamaMTMD.makeContext(
                        mmprojPath: mmprojURL.path, model: m, threads: Int32(settings.threads))
                    engine.visionFileName = engine.mtmdContext != nil ? visionFile.fileName : nil
                }
            }

            engine.chatTemplate = engine.metaValueLocked("tokenizer.chat_template")
            engine.activeConversationID = nil
            engine.processedTokens = []
            engine.lastWarmSave = nil
            return nil
        }

        if let failure = outcome {
            await setMainState(.failed, error: failure)
            _ = await runOnGenQueue { engine -> Bool in engine.teardownLocked(); return true }
            return
        }

        await MainActor.run {
            self.loadedModelName = modelFile.fileName
            self.visionReady = visionFileName != nil
            self.state = .ready
            TelemetryHub.shared.update {
                $0.phase = "ready"
                $0.contextLength = settings.contextLength
                $0.mtpActive = mtpEnabled
            }
            TelemetryHub.shared.pushFlow(LayerFlowEvent(
                step: 0,
                residency: settings.residency,
                residencyDescription: GhostEngine.residencyDescription(settings.residency)
            ))
        }
    }

    func unload() async {
        _ = await runOnGenQueue { engine -> Bool in engine.teardownLocked(); return true }
        await MainActor.run {
            self.loadedModelName = nil
            self.visionReady = false
            self.state = .empty
            TelemetryHub.shared.reset()
        }
    }

    func reload(settings: EngineSettings, modelFile: LocalModelFile, visionFile: LocalModelFile? = nil) async {
        await load(settings: settings, modelFile: modelFile, visionFile: visionFile)
    }

    func cancelGeneration() {
        generationCancelled = true
    }

    func lastWarmSaveInfo() async -> WarmSave? {
        await runOnGenQueue { engine in engine.lastWarmSave }
    }

    /// The fingerprint checkpoints must match to count as warm, or nil when no
    /// model is loaded.
    func currentFingerprint() async -> String? {
        await runOnGenQueue { engine -> String? in
            engine.model == nil ? nil : engine.currentFingerprintLocked()
        }
    }

    // MARK: - Generation

    nonisolated func generate(request: GenerateRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            genQueue.async { [weak self] in
                guard let self else { continuation.finish(); return }
                do {
                    try self.runGenerationLocked(request) { token in
                        continuation.yield(token)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    // MARK: - Generation core (genQueue only)

    private func runGenerationLocked(_ request: GenerateRequest, yield: (String) -> Void) throws {
        guard let context, let vocab else {
            throw LlamaBridgeError.contextFailed
        }
        let convo = request.conversation

        generationCancelled = false
        setPhase("prefill")
        DispatchQueue.main.async { self.state = .generating }

        // Switch conversations: wipe seq 0 and start a fresh context window.
        if activeConversationID != convo.id {
            LlamaState.removeTokens(context: context, seq: 0, from: 0, to: -1)
            processedTokens = []
            activeConversationID = convo.id
        }

        // Build the chat transcript. Images ride on user messages.
        var messages: [(role: String, content: String, image: String?)] = [("system", request.systemPrompt, nil)]
        for m in convo.messages {
            let role = m.role == .assistant ? "assistant" : "user"
            if m.role == .system { continue }
            if m.role == .assistant && m.content.isEmpty { continue }
            messages.append((role, m.content, m.imagePath))
        }
        if let instruction = request.continueInstruction {
            messages.append(("user", instruction, nil))
        }

        var logitsIdx: Int32 = -1
        var hiddenForDraft: [Float] = []

        // Vision path: any attached image routes the whole turn through mtmd.
        // Image turns defeat token-prefix Warm Start (image tokens are not a
        // plain text prefix), so the full prompt is re-prefilled with the
        // images encoded inline.
        let hasImages = messages.contains { $0.image != nil }
        if hasImages {
            guard let mtmd = mtmdContext, settings.useVisionProjector else {
                throw LlamaBridgeError.loadFailed(
                    "an image is attached but no vision projector is loaded — enable the mmproj toggle and load a mmproj GGUF")
            }

            LlamaState.removeTokens(context: context, seq: 0, from: 0, to: -1)
            processedTokens = []

            // Manual ChatML rendering with the media marker where images sit.
            var rendered = ""
            var bitmaps: [LlamaMTMD.Bitmap] = []
            for m in messages {
                rendered += "\u{3C}|im_start|\u{3E}" + m.role + "\n"
                var imageOK = false
                if let fileName = m.image {
                    let url = StatePaths.attachmentsDirectory.appendingPathComponent(fileName)
                    if let bmp = LlamaMTMD.Bitmap(fromFile: mtmd, path: url.path) {
                        bitmaps.append(bmp)
                        rendered += "\u{3C}|vision_start|\u{3E}" + LlamaMTMD.mediaMarker
                            + "\u{3C}|vision_end|\u{3E}\n"
                        imageOK = true
                    }
                }
                if !imageOK {
                    // Corrupt or missing image: degrade to text-only for this message.
                    if m.image != nil {
                        rendered += "(an image was attached but could not be loaded)\n"
                    }
                }
                rendered += m.content + "\u{3C}|im_end|\u{3E}\n"
            }
            rendered += "\u{3C}|im_start|\u{3E}assistant\n"

            guard let chunks = LlamaMTMD.tokenizeTextAndImages(
                ctx: mtmd, vocab: vocab, renderedText: rendered, bitmaps: bitmaps) else {
                throw LlamaBridgeError.decodeFailed(1) // marker/bitmap mismatch or preprocessing error
            }
            let rc = LlamaMTMD.evalChunks(ctx: mtmd, lctx: context, chunks: chunks, seqId: 0, nBatch: 256)
            mtmd_input_chunks_free(chunks)
            guard rc == 0 else { throw LlamaBridgeError.decodeFailed(rc) }

            hiddenForDraft = embeddingsAt(context: context, index: 0)
            logitsIdx = -1
        } else {
            // Text path with Warm Start prefix reuse.
            let rendered = try applyChatTemplate(messages.map { ($0.role, $0.content) }, addAssistant: true)
            let promptTokens = try LlamaTokens.tokenize(vocab: vocab, text: rendered, special: true)

            var startIndex = 0
            if let stateName = convo.stateFile,
               convo.stateFingerprint == currentFingerprintLocked() {
                let saved = LlamaState.loadSeq(context: context, destSeq: 0, fileURL: StatePaths.stateURL(named: stateName))
                if saved.count > 0, saved.count <= promptTokens.count,
                   Array(promptTokens.prefix(saved.count)) == saved {
                    startIndex = saved.count
                    processedTokens = saved
                    setPhase("warm resume (" + String(saved.count) + " tokens restored)")
                }
            }
            if startIndex == 0 {
                LlamaState.removeTokens(context: context, seq: 0, from: 0, to: -1)
                processedTokens = []
            } else if startIndex == promptTokens.count {
                // Fully warm (regeneration): roll back the last few committed tokens
                // and re-prefill them so logits and embeddings are fresh.
                let refill = min(8, startIndex)
                startIndex -= refill
                LlamaState.removeTokens(context: context, seq: 0, from: Int32(startIndex), to: -1)
                processedTokens = Array(processedTokens.prefix(startIndex))
            }

            var index = startIndex
            var lastChunkCount = 0
            while index < promptTokens.count {
                let end = min(index + 512, promptTokens.count)
                let chunk = Array(promptTokens[index..<end])
                try LlamaDecode.decodeTokens(context: context, tokens: chunk)
                processedTokens.append(contentsOf: chunk)
                index = end
                lastChunkCount = chunk.count
            }
            let frontierAfterPrefill = llama_memory_seq_pos_max(llama_get_memory(context), 0)
            awaitMain { hub in
                hub.update { $0.contextUsed = Int(frontierAfterPrefill) + 1 }
            }

            hiddenForDraft = lastChunkCount > 0
                ? embeddingsAt(context: context, index: Int32(lastChunkCount - 1))
                : []
            logitsIdx = -1
        }

        let sampler = RawSampler(
            temperature: request.temperature,
            minP: settings.minP,
            seed: UInt32.random(in: 0..<UInt32.max)
        )

        var pendingSample: (token: llama_token, logitsIdx: Int32)? = nil
        var draftCandidate: llama_token? = nil
        var produced = 0
        let maxNew = 2048

        var sampleStart = DispatchTime.now()
        var producedSinceSample = 0

        while produced < maxNew && !generationCancelled {
            let memory = llama_get_memory(context)
            let frontier = llama_memory_seq_pos_max(memory, 0)
            if frontier >= Int32(settings.contextLength - 2) {
                yield("\n\n(context window full — increase context in Settings)")
                break
            }

            let t: llama_token
            if let pending = pendingSample {
                t = pending.token
                logitsIdx = pending.logitsIdx
                pendingSample = nil
            } else {
                t = sampler.sample(context: context, logitsIndex: logitsIdx)
            }
            if llama_vocab_is_eog(vocab, t) { break }

            // Propose a draft candidate for the position after t. Uses the hidden
            // state captured at the end of the previous step.
            draftCandidate = nil
            if let draft = draftContext, !mtpDisabled {
                let outcome = LlamaMTP.draftStep(
                    draft: draft, token: t, position: 0,
                    stateEmbedding: hiddenForDraft, nEmbd: nEmbd, nVocab: nVocab)
                if outcome.proposed {
                    draftCandidate = outcome.candidate
                } else {
                    mtpDisabled = true
                }
            }

            var pendingTokens = [t]
            var speculative = false
            if let candidate = draftCandidate {
                pendingTokens.append(candidate)
                speculative = true
            }

            try LlamaDecode.decodeTokens(context: context, tokens: pendingTokens)
            yield(piece(t))
            produced += 1
            producedSinceSample += 1

            var acceptedThisStep = false
            if speculative {
                mtpAttempts += 1
                let s = sampler.sample(context: context, logitsIndex: 0) // truth for the position after t
                if llama_vocab_is_eog(vocab, s) { break }
                yield(piece(s))
                produced += 1
                producedSinceSample += 1
                if s == pendingTokens[1] {
                    mtpAccepts += 1
                    acceptedThisStep = true
                    logitsIdx = 1
                } else {
                    // Reject the drafted token: roll its KV position back and keep
                    // the already-sampled token for the next commit.
                    let newFrontier = llama_memory_seq_pos_max(memory, 0)
                    LlamaState.removeTokens(context: context, seq: 0, from: newFrontier, to: -1)
                    logitsIdx = 0
                    pendingSample = (s, 0)
                }
            } else {
                logitsIdx = 0
            }

            // Hidden state at the new frontier feeds the next draft step.
            hiddenForDraft = embeddingsAt(context: context, index: acceptedThisStep ? 1 : 0)

            if producedSinceSample >= 32 {
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds - sampleStart.uptimeNanoseconds) / 1e9
                let tps = elapsed > 0 ? Double(producedSinceSample) / elapsed : 0
                let acceptance = mtpAttempts > 0 ? Double(mtpAccepts) / Double(mtpAttempts) : 0
                let sample = TelemetryCollector.shared.sample()
                let currentFrontier = llama_memory_seq_pos_max(memory, 0)
                awaitMain { hub in
                    hub.update {
                        $0.tokensPerSecond = tps
                        $0.footprintMB = sample.footprintMB
                        $0.residentMB = sample.residentMB
                        $0.pageFaults = sample.pageFaults
                        $0.pageInsMB = sample.pageInsMB
                        $0.mtpAcceptance = acceptance
                        $0.contextUsed = Int(currentFrontier) + 1
                        $0.phase = "decoding"
                    }
                    hub.pushFlow(LayerFlowEvent(
                        step: produced,
                        residency: self.settings.residency,
                        residencyDescription: GhostEngine.residencyDescription(self.settings.residency)
                    ))
                }
                sampleStart = DispatchTime.now()
                producedSinceSample = 0

                // Auto-disable the draft path if it clearly isn't helping.
                if mtpAttempts >= 64, acceptance < 0.05 {
                    mtpDisabled = true
                }
            }
        }

        setPhase(generationCancelled ? "stopped" : "ready")
        DispatchQueue.main.async { self.state = .ready }
    }

    private func embeddingsAt(context: OpaquePointer, index: Int32) -> [Float] {
        guard let src = llama_get_embeddings_ith(context, index) else { return [] }
        var out = [Float](repeating: 0, count: Int(nEmbd))
        memcpy(&out, src, Int(nEmbd) * MemoryLayout<Float>.stride)
        return out
    }

    private func piece(_ token: llama_token) -> String {
        guard let vocab else { return "" }
        return LlamaTokens.detokenize(vocab: vocab, token: token)
    }

    // MARK: - Chat template

    private func applyChatTemplate(_ messages: [(String, String)], addAssistant: Bool) throws -> String {
        // Keep the C strings alive for the duration of the call.
        var cStrings: [UnsafeMutablePointer<CChar>] = []
        defer { cStrings.forEach { free($0) } }
        var cMessages: [llama_chat_message] = []
        for (role, content) in messages {
            let r = strdup(role)
            let c = strdup(content)
            cStrings.append(contentsOf: [r!, c!])
            cMessages.append(llama_chat_message(role: r, content: c))
        }

        let tmpl = chatTemplate ?? "chatml"
        var estimated = 4096
        for (_, content) in messages { estimated += content.utf8.count * 4 }
        for _ in 0..<3 {
            var buffer = [CChar](repeating: 0, count: estimated)
            let n = llama_chat_apply_template(
                tmpl, cMessages, cMessages.count, addAssistant, &buffer, Int32(buffer.count))
            if n >= 0 { return String(cString: buffer) }
            if estimated > 1 << 24 { break }
            estimated *= 2
        }
        // Fallback: manual ChatML rendering.
        var out = ""
        for (role, content) in messages {
            out += "\u{3C}|im_start|\u{3E}" + role + "\n" + content + "\u{3C}|im_end|\u{3E}\n"
        }
        if addAssistant {
            out += "\u{3C}|im_start|\u{3E}assistant\n"
        }
        return out
    }

    // MARK: - Warm Start checkpointing

    /// Saves seq 0's state for the active conversation. Call after a turn ends.
    func checkpoint(conversation: Conversation) async -> WarmSave? {
        let file = conversation.stateFile ?? (conversation.id.uuidString + ".gmstate")
        return await runOnGenQueue { engine -> WarmSave? in
            guard engine.model != nil, engine.context != nil,
                  engine.activeConversationID == conversation.id else { return nil }
            let ok = LlamaState.saveSeq(
                context: engine.context!, seq: 0,
                tokens: engine.processedTokens,
                fileURL: StatePaths.stateURL(named: file))
            guard ok else { return nil }
            let save = WarmSave(
                conversationID: conversation.id,
                fileName: file,
                tokenCount: engine.processedTokens.count,
                fingerprint: engine.currentFingerprintLocked())
            engine.lastWarmSave = save
            return save
        }
    }

    // MARK: - Helpers

    private func teardownLocked() {
        if let ctx = draftContext { llama_free(ctx) }
        draftContext = nil
        if let ctx = context { llama_free(ctx) }
        context = nil
        if let mtmd = mtmdContext { LlamaMTMD.freeContext(mtmd) }
        mtmdContext = nil
        visionFileName = nil
        if let m = model { llama_model_free(m) }
        model = nil
        vocab = nil
        activeConversationID = nil
        processedTokens = []
        lastWarmSave = nil
    }

    private func currentFingerprintLocked() -> String {
        (modelFileName ?? "?") + "|ctx" + String(settings.contextLength) + "|" + settings.residency.rawValue
    }

    private func metaValueLocked(_ key: String) -> String? {
        guard let model else { return nil }
        var buffer = [CChar](repeating: 0, count: 8192)
        let written = llama_model_meta_val_str(model, key, &buffer, buffer.count)
        guard written > 0 else { return nil }
        return String(cString: buffer)
    }

    private func setPhase(_ phase: String) {
        awaitMain { hub in
            hub.update { $0.phase = phase }
        }
    }

    private func awaitMain(_ apply: @escaping (TelemetryHub) -> Void) {
        DispatchQueue.main.async {
            apply(TelemetryHub.shared)
        }
    }

    private func setMainState(_ engineState: EngineState, error: String?) async {
        await MainActor.run {
            self.state = engineState
            self.loadError = error
            TelemetryHub.shared.update { $0.phase = engineState.rawValue }
        }
    }

    private func runOnGenQueue<T>(_ work: @escaping (GhostEngine) -> T) async -> T {
        await withCheckedContinuation { continuation in
            genQueue.async {
                continuation.resume(returning: work(self))
            }
        }
    }

    static func residencyDescription(_ profile: ResidencyProfile) -> String {
        switch profile {
        case .low: return "Full Stream: tensor rows read from SSD on demand"
        case .medium: return "Pinned Trunk: marked tensors resident, rest streamed"
        case .high: return "Shove It In: whole model resident"
        }
    }
}

import Foundation

// MARK: - Messages & conversations

enum MessageRole: String, Codable {
    case system
    case user
    case assistant
    case tool
}

struct ChatMessage: Codable, Identifiable, Equatable {
    var id: UUID
    var role: MessageRole
    var content: String
    var toolName: String?
    /// File name inside Documents/Attachments for an attached image (user messages).
    var imagePath: String?
    var createdAt: Date
    /// True when this message is the branch point the conversation was forked from.
    var branchParentID: UUID?

    init(role: MessageRole, content: String, toolName: String? = nil, imagePath: String? = nil) {
        self.id = UUID()
        self.role = role
        self.content = content
        self.toolName = toolName
        self.imagePath = imagePath
        self.createdAt = Date()
        self.branchParentID = nil
    }
}

struct Conversation: Codable, Identifiable, Equatable {
    var id: UUID
    var title: String
    var skillID: UUID
    var messages: [ChatMessage]
    var createdAt: Date
    var updatedAt: Date
    /// llama.cpp state checkpoint file for Warm Start (nil until first exchange).
    var stateFile: String?
    /// Token count captured in `stateFile`.
    var stateTokenCount: Int
    /// Engine fingerprint the checkpoint was created with (model + ctx + residency).
    var stateFingerprint: String?
    /// Conversation this one was branched from (nil for a root conversation).
    var parentID: UUID?

    init(title: String, skillID: UUID) {
        self.id = UUID()
        self.title = title
        self.skillID = skillID
        self.messages = []
        self.createdAt = Date()
        self.updatedAt = Date()
        self.stateFile = nil
        self.stateTokenCount = 0
        self.stateFingerprint = nil
        self.parentID = nil
    }
}

// MARK: - Skills

struct Skill: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var persona: String
    var systemPrompt: String
    var enabledTools: Set<String>
    var temperature: Double
    /// Optional for backward-compatible decoding of older skill files.
    var speakReplies: Bool?
    var isBuiltIn: Bool

    init(id: UUID = UUID(), name: String, persona: String, systemPrompt: String,
         enabledTools: Set<String> = [], temperature: Double = 0.8, isBuiltIn: Bool = false,
         speakReplies: Bool = false) {
        self.id = id
        self.name = name
        self.persona = persona
        self.systemPrompt = systemPrompt
        self.enabledTools = enabledTools
        self.temperature = temperature
        self.speakReplies = speakReplies
        self.isBuiltIn = isBuiltIn
    }

    static func builtInSkills() -> [Skill] {
        [
            Skill(
                id: UUID(),
                name: "Bare Chat",
                persona: "Direct assistant",
                systemPrompt: """
                You are Ghost Milk, a fully offline assistant running on the user's iPhone. \
                Be concise, helpful and honest. No preamble, no filler.
                """,
                temperature: 0.7,
                isBuiltIn: true
            ),
            Skill(
                id: UUID(),
                name: "Ghostwriter",
                persona: "Invisible writing partner",
                systemPrompt: """
                You are the Ghostwriter. The user gives you a topic, notes or a rough brief and you \
                return polished writing in their implied voice: emails, messages, posts, short docs. \
                Produce only the finished text — no commentary, no options, no meta-talk. Match the \
                register the brief implies (formal, warm, punchy) and keep it as short as the job allows.
                """,
                temperature: 0.8,
                isBuiltIn: true
            ),
            Skill(
                id: UUID(),
                name: "Reverse Ghostwriter",
                persona: "Persona rewriter",
                systemPrompt: """
                You are the Reverse Ghostwriter. The user hands you their rough draft — a text, email, \
                apology — and you rewrite it in the persona they name. If no persona is named, ask once, \
                then rewrite. Output only the rewritten text. Fully commit to the persona's voice, \
                cadence and quirks while keeping the user's meaning intact. Never break character, \
                never add explanations.
                """,
                temperature: 0.9,
                isBuiltIn: true
            ),
        ]
    }
}

// MARK: - Residency profiles & model profiles

/// Controls how much of the trunk stays resident in RAM.
/// Low streams every tensor row from SSD on demand, Medium pins what the arch marks,
/// High reads the whole model up front.
enum ResidencyProfile: String, Codable, CaseIterable, Identifiable {
    case low
    case medium
    case high

    var id: String { rawValue }

    var title: String {
        switch self {
        case .low: return "Low — Full Stream"
        case .medium: return "Medium — Pinned Trunk"
        case .high: return "High — Shove It In"
        }
    }

    var blurb: String {
        switch self {
        case .low: return "Everything streamed from SSD, layer by layer. Tiny footprint, slowest."
        case .medium: return "Hot tensors pinned in RAM, the rest streamed. Sane default."
        case .high: return "Whole model resident. Fast, until the iPhone screams."
        }
    }

    var memoryEstimate: String {
        switch self {
        case .low: return "≈1.5–2.5 GB"
        case .medium: return "≈3–4.5 GB"
        case .high: return "≈6 GB+"
        }
    }
}

struct ModelProfile: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    /// Hugging Face repo id holding the GGUF files.
    var repoID: String
    /// True for the exclusive v1 resident; only it gets residency tuning.
    var isPrimary: Bool
    /// GGUF filename patterns matched (case-insensitive) against the repo's file list.
    /// The MTP file replaces the base file when present (it embeds the draft head).
    var basePattern: String
    var mtpPattern: String?

    init(id: String, name: String, repoID: String, isPrimary: Bool,
         basePattern: String, mtpPattern: String? = nil) {
        self.id = id
        self.name = name
        self.repoID = repoID
        self.isPrimary = isPrimary
        self.basePattern = basePattern
        self.mtpPattern = mtpPattern
    }

    static func defaultProfiles() -> [ModelProfile] {
        [
            ModelProfile(
                id: "bonsai-2.5-27b",
                name: "Bonsai 2.5 27B — PTQ1_0 ternary (primary)",
                repoID: "prism-ml/Ternary-Bonsai-2.5-27B-GGUF",
                isPrimary: true,
                basePattern: "PTQ1_0",
                mtpPattern: "PTQ1_0"
            ),
            ModelProfile(
                id: "bonsai-2-9b",
                name: "Bonsai 2 9B (supported, not optimized)",
                repoID: "prism-ml/Ternary-Bonsai-2-9B-gguf",
                isPrimary: false,
                basePattern: "PTQ1_0",
                mtpPattern: "MTP"
            ),
        ]
    }
}

// MARK: - Engine settings

struct EngineSettings: Codable, Equatable {
    var contextLength: Int
    var residency: ResidencyProfile
    var threads: Int
    var temperature: Double
    var minP: Double
    /// mmproj (vision projector) is a per-install toggle, off by default.
    var useVisionProjector: Bool
    /// Network access for the agent's web tool — off by default, breaks
    /// anonymity while on. Optional for backward-compatible decoding.
    var webAccessEnabled: Bool?
    var selectedModelProfileID: String

    static let `default` = EngineSettings(
        contextLength: 4096,
        residency: .medium,
        threads: 4,
        temperature: 0.8,
        minP: 0.0,
        useVisionProjector: false,
        webAccessEnabled: false,
        selectedModelProfileID: "bonsai-2.5-27b"
    )
}

// MARK: - Telemetry

struct TelemetrySnapshot: Codable, Equatable {
    var tokensPerSecond: Double = 0
    var prefillTokensPerSecond: Double = 0
    var footprintMB: Double = 0
    var residentMB: Double = 0
    var pageFaults: Int64 = 0
    var pageInsMB: Double = 0
    var mtpAcceptance: Double = 0
    var mtpActive: Bool = false
    var contextUsed: Int = 0
    var contextLength: Int = 0
    var phase: String = "idle"
}

/// One entry in the layer-flow visualization: what the engine did for a decode step.
struct LayerFlowEvent: Equatable {
    var step: Int
    var residency: ResidencyProfile
    var residencyDescription: String
}

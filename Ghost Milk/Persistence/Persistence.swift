import Foundation

/// Generic atomic JSON file store. Everything Ghost Milk persists is a JSON
/// document in Application Support — local only, wipeable with one tap.
final class JSONFileStore<T: Codable> {
    private let url: URL

    init(_ filename: String) {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.url = dir.appendingPathComponent(filename)
    }

    func load() -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    func save(_ value: T) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

final class ChatStore: ObservableObject {
    @Published var conversations: [Conversation] = []
    @Published var currentID: UUID?

    private let store = JSONFileStore<[Conversation]>("chats.json")

    init() {
        conversations = store.load() ?? []
        currentID = conversations.first?.id
    }

    var current: Conversation? {
        guard let id = currentID else { return nil }
        return conversations.first { $0.id == id }
    }

    func newConversation(skill: Skill) {
        let convo = Conversation(title: "New chat", skillID: skill.id)
        conversations.insert(convo, at: 0)
        currentID = convo.id
        persist()
    }

    func update(_ conversation: Conversation) {
        if let idx = conversations.firstIndex(where: { $0.id == conversation.id }) {
            conversations[idx] = conversation
        } else {
            conversations.insert(conversation, at: 0)
        }
        persist()
    }

    /// Time travel: fork a conversation from a message index. The fork keeps the
    /// parent's Warm Start checkpoint under its own file name, so if the branch
    /// point lies inside the checkpointed prefix it resumes instantly, without
    /// re-prefill.
    func branch(_ conversation: Conversation, at messageIndex: Int) -> Conversation {
        var fork = Conversation(title: conversation.title + " (branch)", skillID: conversation.skillID)
        fork.messages = Array(conversation.messages.prefix(messageIndex + 1))
        fork.parentID = conversation.id
        if let stateFile = conversation.stateFile {
            let src = StatePaths.stateURL(named: stateFile)
            let forkName = fork.id.uuidString + ".gmstate"
            let dst = StatePaths.stateURL(named: forkName)
            if (try? FileManager.default.copyItem(at: src, to: dst)) != nil {
                fork.stateFile = forkName
                fork.stateTokenCount = conversation.stateTokenCount
                fork.stateFingerprint = conversation.stateFingerprint
            }
        }
        conversations.insert(fork, at: 0)
        currentID = fork.id
        persist()
        return fork
    }

    /// Walks up the parent chain to the root of a conversation's family.
    func familyRoot(for conversation: Conversation) -> Conversation {
        var node = conversation
        while let parentID = node.parentID,
              let parent = conversations.first(where: { $0.id == parentID }) {
            node = parent
        }
        return node
    }

    /// The root plus every descendant, ordered oldest first — the branch tree.
    func branches(from root: Conversation) -> [Conversation] {
        var result = [root]
        var changed = true
        while changed {
            changed = false
            for convo in conversations where !result.contains(where: { $0.id == convo.id }) {
                if let parentID = convo.parentID, result.contains(where: { $0.id == parentID }) {
                    result.append(convo)
                    changed = true
                }
            }
        }
        return result.sorted { $0.createdAt < $1.createdAt }
    }

    func delete(_ conversation: Conversation) {
        conversations.removeAll { $0.id == conversation.id }
        if currentID == conversation.id { currentID = conversations.first?.id }
        if let stateFile = conversation.stateFile {
            try? FileManager.default.removeItem(at: StatePaths.stateURL(named: stateFile))
        }
        persist()
    }

    func wipeAll() {
        conversations.forEach { convo in
            if let stateFile = convo.stateFile {
                try? FileManager.default.removeItem(at: StatePaths.stateURL(named: stateFile))
            }
        }
        conversations = []
        currentID = nil
        persist()
    }

    private func persist() {
        store.save(conversations)
    }
}

final class SkillStore: ObservableObject {
    @Published var skills: [Skill] = Skill.builtInSkills()
    private let store = JSONFileStore<[Skill]>("skills.json")

    init() {
        if let saved = store.load(), !saved.isEmpty {
            skills = saved
        } else {
            store.save(skills)
        }
    }

    func skill(id: UUID?) -> Skill {
        guard let id, let s = skills.first(where: { $0.id == id }) else {
            return skills.first { $0.name == "Bare Chat" } ?? skills[0]
        }
        return s
    }

    func save(_ skill: Skill) {
        if let idx = skills.firstIndex(where: { $0.id == skill.id }) {
            skills[idx] = skill
        } else {
            skills.append(skill)
        }
        persist()
    }

    func delete(_ skill: Skill) {
        guard !skill.isBuiltIn else { return }
        skills.removeAll { $0.id == skill.id }
        persist()
    }

    func wipeAll() {
        skills = Skill.builtInSkills()
        persist()
    }

    private func persist() { store.save(skills) }
}

/// The rolling memory digest: short facts the user wants carried into every
/// session, kept as a local file they own and can wipe.
final class MemoryStore: ObservableObject {
    @Published var facts: [String] = []
    private let store = JSONFileStore<[String]>("memory.json")

    init() {
        facts = store.load() ?? []
    }

    func remember(_ fact: String) {
        let trimmed = fact.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        facts.append(trimmed)
        if facts.count > 128 { facts.removeFirst(facts.count - 128) }
        persist()
    }

    func forget(_ fact: String) {
        facts.removeAll { $0 == fact }
        persist()
    }

    func search(_ query: String) -> [String] {
        let q = query.lowercased()
        return facts.filter { $0.lowercased().contains(q) }
    }

    func wipeAll() {
        facts = []
        persist()
    }

    private func persist() { store.save(facts) }
}

final class SettingsStore: ObservableObject {
    @Published var settings: EngineSettings = .default {
        didSet { JSONFileStore<EngineSettings>("settings.json").save(settings) }
    }

    init() {
        if let saved = JSONFileStore<EngineSettings>("settings.json").load() {
            settings = saved
        }
    }
}

/// Central path helpers. `Documents/Models` holds GGUFs (importable via Files,
/// `Documents/States` holds Warm Start checkpoints.
enum StatePaths {
    static var modelsDirectory: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Models", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var statesDirectory: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("States", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var workspaceDirectory: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Workspace", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var attachmentsDirectory: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Attachments", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func stateURL(named name: String) -> URL {
        statesDirectory.appendingPathComponent(name)
    }
}

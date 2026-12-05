import Foundation

/// What a tool returns: text for the conversation, plus an optional image
/// file (name inside Documents/Attachments) that rides on the tool-result
/// message and goes through the vision pipeline.
struct ToolOutcome {
    var text: String
    var imageFile: String?
}

/// A tool the agent can call. Arguments arrive as the JSON object the model
/// produced; the result is plain text fed back into the conversation.
/// `run` is async so tools may hit the network or wait for page loads.
protocol AgentTool {
    var id: String { get }
    var description: String { get }
    func run(arguments: [String: Any]) async throws -> ToolOutcome
}

enum ToolError: LocalizedError {
    case missingArgument(String)
    case invalidPath
    case notFound

    var errorDescription: String? {
        switch self {
        case .missingArgument(let name): return "missing argument: \(name)"
        case .invalidPath: return "path escapes the sandboxed workspace"
        case .notFound: return "not found"
        }
    }
}

/// Sandbox enforcement: everything the agent touches lives under
/// Documents/Workspace — relative names only.
func sandboxedWorkspaceURL(_ rawPath: String) throws -> URL {
    let base = StatePaths.workspaceDirectory
    var cleaned = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
    if cleaned.hasPrefix("/") { cleaned.removeFirst() }
    guard !cleaned.isEmpty, !cleaned.contains("..") else { throw ToolError.invalidPath }
    let url = base.appendingPathComponent(cleaned)
    guard url.standardizedFileURL.path.hasPrefix(base.standardizedFileURL.path) else {
        throw ToolError.invalidPath
    }
    return url
}

// MARK: - Workspace tools

struct WorkspaceWriteTool: AgentTool {
    let id = "workspace_write"
    let description = "Write text to a file inside the sandboxed workspace. Arguments: {\"path\": \"name.txt\", \"content\": \"...\"}"

    func run(arguments: [String: Any]) async throws -> ToolOutcome {
        guard let path = arguments["path"] as? String else { throw ToolError.missingArgument("path") }
        guard let content = arguments["content"] as? String else { throw ToolError.missingArgument("content") }
        let url = try sandboxedWorkspaceURL(path)
        try content.write(to: url, atomically: true, encoding: .utf8)
        return ToolOutcome(text: "wrote \(content.count) bytes to \(path)", imageFile: nil)
    }
}

struct WorkspaceReadTool: AgentTool {
    let id = "workspace_read"
    let description = "Read a file from the sandboxed workspace. Arguments: {\"path\": \"name.txt\"}"

    func run(arguments: [String: Any]) async throws -> ToolOutcome {
        guard let path = arguments["path"] as? String else { throw ToolError.missingArgument("path") }
        let url = try sandboxedWorkspaceURL(path)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { throw ToolError.notFound }
        return ToolOutcome(text: String(text.prefix(6000)), imageFile: nil)
    }
}

struct WorkspaceListTool: AgentTool {
    let id = "workspace_list"
    let description = "List files in the sandboxed workspace. Arguments: {}"

    func run(arguments: [String: Any]) async throws -> ToolOutcome {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(atPath: StatePaths.workspaceDirectory.path)) ?? []
        guard !files.isEmpty else { return ToolOutcome(text: "(workspace is empty)", imageFile: nil) }
        return ToolOutcome(text: files.joined(separator: "\n"), imageFile: nil)
    }
}

// MARK: - Notes & memory tools

final class NotesTool: AgentTool {
    let id = "notes_save"
    let description = "Save a note to the local notes file. Arguments: {\"text\": \"...\"}"
    private let memory: MemoryStore

    init(memory: MemoryStore) { self.memory = memory }

    func run(arguments: [String: Any]) async throws -> ToolOutcome {
        guard let text = arguments["text"] as? String else { throw ToolError.missingArgument("text") }
        memory.remember(text)
        return ToolOutcome(text: "note saved", imageFile: nil)
    }
}

final class MemoryRecallTool: AgentTool {
    let id = "memory_recall"
    let description = "Search the user's saved memory facts. Arguments: {\"query\": \"...\"}"
    private let memory: MemoryStore

    init(memory: MemoryStore) { self.memory = memory }

    func run(arguments: [String: Any]) async throws -> ToolOutcome {
        guard let query = arguments["query"] as? String else { throw ToolError.missingArgument("query") }
        let hits = memory.search(query)
        guard !hits.isEmpty else { return ToolOutcome(text: "(no memories matched)", imageFile: nil) }
        return ToolOutcome(text: hits.prefix(12).joined(separator: "\n"), imageFile: nil)
    }
}

// MARK: - Web fetch (opt-in, breaks anonymity while enabled)

struct WebFetchTool: AgentTool {
    let id = "web_fetch"
    let description = "Fetch a web page over the network and return its readable text, without showing it in the browser. Arguments: {\"url\": \"https://example.com/page\"}"

    func run(arguments: [String: Any]) async throws -> ToolOutcome {
        guard let raw = arguments["url"] as? String,
              let url = URL(string: raw),
              url.scheme?.lowercased() == "https" else {
            throw ToolError.missingArgument("url (https only)")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        _ = request
        let (data, _) = try await URLSession.shared.data(from: url)
        return ToolOutcome(text: String(Self.extractText(from: data).prefix(8000)), imageFile: nil)
    }

    /// Crude but dependency-free readability extraction: drop script/style
    /// blocks, strip tags, decode the common entities, collapse whitespace.
    static func extractText(from data: Data) -> String {
        guard let html = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1) else { return "(unreadable page)" }
        var text = html
        for pattern in ["(?is)<script[\\s\\S]*?</script>",
                        "(?is)<style[\\s\\S]*?</style>",
                        "(?is)<noscript[\\s\\S]*?</noscript>",
                        "(?is)<svg[\\s\\S]*?</svg>",
                        "(?is)<!--.*?-->"] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        text = text.replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression)
        let entities = [("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""),
                        ("&#39;", "'"), ("&apos;", "'"), ("&nbsp;", " ")]
        for (entity, replacement) in entities {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }
        text = text.replacingOccurrences(of: "[\\t\\r]+", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: " +", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?m)^ $", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Opens a URL in the shared in-app browser — the user watching the Browser
/// tab sees the agent's navigation live — and returns the page as text,
/// rendered screenshot, or both, exactly as the tool call requests.
struct BrowserOpenTool: AgentTool {
    let id = "browser_open"
    let description = "Open a page in the shared browser (visible to the user) and get it back as text, a rendered screenshot the model can see with its vision, or both. Arguments: {\"url\": \"https://example.com/page\", \"mode\": \"text\" | \"rendered\" | \"both\"} — mode is required, there is no default."
    let browser: BrowserCore

    func run(arguments: [String: Any]) async throws -> ToolOutcome {
        guard let raw = arguments["url"] as? String else {
            throw ToolError.missingArgument("url")
        }
        guard let mode = arguments["mode"] as? String else {
            throw ToolError.missingArgument(
                "mode — \"text\", \"rendered\" or \"both\"; it is part of the tool call, no default")
        }

        switch mode {
        case "text":
            return ToolOutcome(text: try await browser.openAndRead(raw), imageFile: nil)

        case "rendered", "both":
            let bodyText = try await browser.openAndRead(raw)
            let data = try await browser.snapshotData()
            let name = UUID().uuidString + ".jpg"
            try data.write(
                to: StatePaths.attachmentsDirectory.appendingPathComponent(name), options: .atomic)
            let text = mode == "both"
                ? bodyText
                : "(rendered screenshot of the page attached; the text version was not requested)"
            return ToolOutcome(text: text, imageFile: name)

        default:
            throw ToolError.missingArgument(
                "mode — must be \"text\", \"rendered\" or \"both\", got " + mode)
        }
    }
}

// MARK: - Registry

final class ToolRegistry {
    static let allToolIDs = ["workspace_write", "workspace_read", "workspace_list", "notes_save", "memory_recall", "web_fetch", "browser_open"]

    /// Gate for the network tools; wired to the settings switch. Default off.
    var webAccessAllowed: () -> Bool = { false }

    private var tools: [String: AgentTool]

    init(memory: MemoryStore, browser: BrowserCore? = nil) {
        tools = [:]
        let list: [any AgentTool] = [WorkspaceWriteTool(), WorkspaceReadTool(), WorkspaceListTool(),
                                     NotesTool(memory: memory), MemoryRecallTool(memory: memory),
                                     WebFetchTool()] + (browser.map { [BrowserOpenTool(browser: $0)] } ?? [])
        for tool in list {
            tools[tool.id] = tool
        }
    }

    func tool(named name: String) -> AgentTool? {
        if (name == "web_fetch" || name == "browser_open"), !webAccessAllowed() { return nil }
        return tools[name]
    }

    /// Tool declarations injected into the system prompt for enabled tools.
    func declaration(for enabled: Set<String>) -> String {
        guard !enabled.isEmpty else { return "" }
        let lines = enabled.compactMap { id -> String? in
            guard let tool = tools[id] else { return nil }
            return "- \(id): \(tool.description)"
        }
        guard !lines.isEmpty else { return "" }
        return """

        You have tools. To use one, end your turn with exactly one call in a fenced block:

        ```tool
        {"tool": "<tool id>", "arguments": { ... }}
        ```

        After the tool's result arrives as a user message beginning with [tool result], \
        continue the task. Use tools only when they genuinely help.
        """
    }
}

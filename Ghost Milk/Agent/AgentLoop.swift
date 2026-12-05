import Foundation

/// Parses tool calls out of model output and runs the agentic loop:
/// generate, maybe tool call, execute, feed result, generate again.
///
/// The model's native tool syntax (angle-tag XML style) is matched with patterns
/// assembled from unicode escapes, so this source file never contains raw
/// tool-call syntax that could confuse text processing downstream.
enum AgentLoop {
    private static let maxIterations = 6

    private static let toolOpen = "\u{3C}tool\u{3E}"
    private static let toolClose = "\u{3C}/tool\u{3E}"
    private static let thinkOpen = "\u{3C}think\u{3E}"
    private static let thinkClose = "\u{3C}/think\u{3E}"

    struct Turn {
        /// The conversation as it stands after the turn (user message, tool
        /// traffic and the final assistant message all included).
        var conversation: Conversation
        /// Text to show the user (nil when the turn produced only a tool call).
        var visibleText: String?
        /// Tool calls made during this turn.
        var toolCalls: [(name: String, result: String)] = []
    }

    // MARK: - Parsing

    static func parseToolCall(in text: String) -> (name: String, arguments: [String: Any])? {
        // 1. Our declared fenced-JSON format.
        if let block = extractFencedBlock(text), let call = decodeJSON(block) { return call }
        // 2. The model's native tag format.
        if let block = extractNativeBlock(text), let call = decodeNativeBlock(block) { return call }
        // 3. Bare JSON object with a "tool" key.
        if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
           let call = decodeJSON(String(text[start...end])) { return call }
        return nil
    }

    private static func extractFencedBlock(_ text: String) -> String? {
        let lines = text.components(separatedBy: "\n")
        var inside = false
        var buffer: [String] = []
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !inside, trimmed.hasPrefix("```") {
                inside = true
                buffer = []
                continue
            }
            if inside, trimmed == "```" {
                return buffer.joined(separator: "\n")
            }
            if inside { buffer.append(line) }
        }
        return buffer.isEmpty ? nil : buffer.joined(separator: "\n")
    }

    private static func extractNativeBlock(_ text: String) -> String? {
        guard let start = text.range(of: toolOpen) else { return nil }
        guard let end = text.range(of: toolClose, range: start.upperBound..<text.endIndex) else {
            return nil
        }
        return String(text[start.upperBound..<end.lowerBound])
    }

    private static func decodeJSON(_ json: String) -> (String, [String: Any])? {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = (object["tool"] ?? object["name"]) as? String else { return nil }
        let args = object["arguments"] as? [String: Any] ?? object["args"] as? [String: Any] ?? [:]
        return (name, args)
    }

    private static let nativeParameterPattern =
        "\u{3C}(?:parameter=|arg_key=|arg_key\\s*\u{3E})([^\u{3E}\\n]+?)\u{3E}\\n?([\\s\\S]*?)" +
        "(?:\u{3C}/parameter\u{3E}|\u{3C}/arg_key\\s*\u{3E})"
    private static let nativeFunctionPattern = "\u{3C}function=([^\u{3E}\\n]+?)\u{3E}"

    private static func decodeNativeBlock(_ body: String) -> (String, [String: Any])? {
        var name: String?
        var args: [String: Any] = [:]

        if let function = try? NSRegularExpression(pattern: nativeFunctionPattern) {
            let ns = body as NSString
            for match in function.matches(in: body, range: NSRange(location: 0, length: ns.length)) {
                name = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
                break
            }
        }
        if let parameters = try? NSRegularExpression(pattern: nativeParameterPattern) {
            let ns = body as NSString
            for match in parameters.matches(in: body, range: NSRange(location: 0, length: ns.length)) {
                guard match.numberOfRanges > 2 else { continue }
                let key = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
                let raw = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
                args[key] = coerceJSON(raw) ?? raw
            }
        }
        guard let n = name else { return nil }
        return (n, args)
    }

    /// Best-effort coercion of tool arguments that are themselves JSON values.
    private static func coerceJSON(_ value: String) -> Any? {
        guard let data = value.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return object
    }

    // MARK: - Cleaning model output

    /// Strips reasoning blocks and tool-call scaffolding from visible text.
    static func cleanVisibleText(_ text: String) -> String {
        var out = text
        if let regex = try? NSRegularExpression(
            pattern: "(?s)\u{3C}think\u{3E}[\\s\\S]*?(?:\u{3C}/think\u{3E}\\s*|$)") {
            out = regex.stringByReplacingMatches(
                in: out, range: NSRange(location: 0, length: (out as NSString).length), withTemplate: "")
        }
        if out.contains("```tool") || out.contains(toolOpen) {
            if let range = out.range(of: "```tool") ?? out.range(of: toolOpen) {
                out = String(out[..<range.lowerBound])
            }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - The loop

    /// Runs the full loop for one user turn, streaming tokens as they arrive.
    static func run(
        prompt: String,
        imagePath: String? = nil,
        conversation: Conversation,
        skill: Skill,
        registry: ToolRegistry,
        memory: MemoryStore,
        engine: GhostEngine,
        onToken: @escaping (String) -> Void
    ) async throws -> Turn {
        var convo = conversation
        convo.messages.append(ChatMessage(role: .user, content: prompt, imagePath: imagePath))
        var turn = Turn(conversation: convo, visibleText: nil)
        var continueInstruction: String? = nil

        for _ in 0..<maxIterations {
            let systemPrompt = skill.systemPrompt + registry.declaration(for: skill.enabledTools)
                + memoryBlock(memory)
            let request = GhostEngine.GenerateRequest(
                systemPrompt: systemPrompt,
                conversation: convo,
                continueInstruction: continueInstruction,
                temperature: skill.temperature
            )

            var raw = ""
            for try await token in engine.generate(request: request) {
                raw += token
                onToken(token)
            }

            if let call = parseToolCall(in: raw) {
                guard skill.enabledTools.contains(call.name) else {
                    turn.visibleText = cleanVisibleText(raw)
                    turn.conversation = convo
                    return turn
                }
                let result: ToolOutcome
                if let tool = registry.tool(named: call.name) {
                    result = (try? await tool.run(arguments: call.arguments))
                        ?? ToolOutcome(text: "tool error: could not run", imageFile: nil)
                } else {
                    result = ToolOutcome(text: "tool error: unknown tool " + call.name, imageFile: nil)
                }
                turn.toolCalls.append((call.name, result.text))
                convo.messages.append(ChatMessage(role: .assistant, content: raw))
                convo.messages.append(ChatMessage(
                    role: .tool,
                    content: "[tool result] " + call.name + ": " + result.text,
                    toolName: call.name,
                    imagePath: result.imageFile
                ))
                continueInstruction = "The tool ran. Continue the task with its result, or give the final answer."
                continue
            }

            turn.visibleText = cleanVisibleText(raw)
            convo.messages.append(ChatMessage(role: .assistant, content: turn.visibleText ?? ""))
            break
        }

        turn.conversation = convo
        return turn
    }

    private static func memoryBlock(_ memory: MemoryStore) -> String {
        guard !memory.facts.isEmpty else { return "" }
        let facts = memory.facts.suffix(20).joined(separator: "\n- ")
        return "\n\nThings the user has told you to remember:\n- " + facts
    }
}

import AVFoundation

/// Streams replies through AVSpeechSynthesizer while tokens arrive.
/// Sentences are queued as they complete, so speech starts early and stays
/// continuous; fully offline, system TTS voice only.
@MainActor
final class SpeechService: ObservableObject {
    private let synthesizer = AVSpeechSynthesizer()
    private var buffer = ""

    init() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: [.duckOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    /// Feed the speakable delta produced by the stream filter.
    func speakDelta(_ text: String) {
        buffer += text
        // Flush complete sentences as they arrive.
        while let range = buffer.rangeOfCharacter(from: CharacterSet(charactersIn: ".!?\n")) {
            let sentence = String(buffer[..<range.upperBound])
            buffer.removeSubrange(..<range.upperBound)
            enqueue(sentence)
        }
        // Long unwieldy chunk: flush at the last word boundary so speech keeps
        // up with a long paragraph that never sees a period.
        if buffer.count > 180, let space = buffer.lastIndex(of: " ") {
            let chunk = String(buffer[..<space])
            buffer.removeSubrange(..<space)
            enqueue(chunk)
        }
    }

    /// Speak whatever is still buffered (end of turn).
    func flush() {
        let rest = buffer
        buffer = ""
        enqueue(rest)
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        buffer = ""
    }

    private func enqueue(_ text: String) {
        var clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        // Light markdown cleanup so the voice doesn't read decoration.
        clean = clean
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "###", with: "")
        guard !clean.isEmpty else { return }
        let utterance = AVSpeechUtterance(string: clean)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        synthesizer.speak(utterance)
    }
}

/// Stateful filter: given the full accumulated reply text so far, returns only
/// the new portion that is safe to speak. Think blocks are suppressed while
/// open, tool-call blocks are suppressed entirely.
final class VoiceStreamFilter {
    private var spokenCount = 0

    func reset() {
        spokenCount = 0
    }

    func speakableDelta(full: String) -> String? {
        let cleaned = AgentLoop.cleanVisibleText(full)
        if cleaned.count > spokenCount {
            let delta = String(cleaned.dropFirst(spokenCount))
            spokenCount = cleaned.count
            return delta
        }
        return nil
    }
}

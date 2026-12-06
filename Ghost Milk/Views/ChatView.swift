import SwiftUI
import PhotosUI

struct ChatView: View {
    @EnvironmentObject var app: AppController

    @State private var draft = ""
    @State private var streaming = false
    @State private var streamingText = ""
    @State private var pickedItem: PhotosPickerItem?
    @State private var attachment: (name: String, data: Data)?
    @State private var voiceMuted = false
    @StateObject private var speech = SpeechService()
    @State private var voiceFilter = VoiceStreamFilter()
    @State private var showModels = false
    @State private var showSkills = false
    @State private var showTelemetry = false
    @State private var showSettings = false
    @State private var showBranches = false
    @State private var showBrowser = false
    @ObservedObject private var hub = TelemetryHub.shared
    @FocusState private var inputFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                messageList
                if engineReady { telemetryRibbon }
                inputBar
            }
            .background(Theme.ink)
            .navigationTitle(currentSkill.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { conversationMenu }
                ToolbarItem(placement: .principal) { modelPill }
                ToolbarItem(placement: .topBarTrailing) { browserButton }
                ToolbarItem(placement: .topBarTrailing) { muteButton }
                ToolbarItem(placement: .topBarTrailing) { skillMenu }
            }
            .sheet(isPresented: $showModels) { ModelManagerView().environmentObject(app) }
            .sheet(isPresented: $showSkills) { SkillsView().environmentObject(app) }
            .sheet(isPresented: $showTelemetry) { TelemetryView().environmentObject(app) }
            .sheet(isPresented: $showSettings) { SettingsView().environmentObject(app) }
            .navigationDestination(isPresented: $showBranches) { BranchTreeView().environmentObject(app) }
            .sheet(isPresented: $showBrowser) {
                BrowserView()
                    .environmentObject(app)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .onChange(of: app.browserOpenRequest) { _ in
                showBrowser = true
            }
        }
    }

    // MARK: - Derived

    private var engineReady: Bool {
        app.engine.state == .ready || app.engine.state == .generating
    }

    private var currentSkill: Skill {
        app.skillStore.skill(id: app.chatStore.current?.skillID)
    }

    // MARK: - Model pill + telemetry ribbon

    private var modelPill: some View {
        Button {
            showModels = true
        } label: {
            HStack(spacing: 6) {
                if app.settingsStore.settings.webAccessEnabled == true {
                    Image(systemName: "globe")
                        .font(.caption2)
                        .foregroundStyle(Theme.danger)
                }
                Circle()
                    .fill(engineReady ? Theme.accent : Theme.textSecondary)
                    .frame(width: 7, height: 7)
                Text(shortModelName)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Theme.card, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.cardStroke, lineWidth: 1))
            .foregroundStyle(Theme.textPrimary)
        }
        .buttonStyle(.plain)
    }

    private var shortModelName: String {
        if app.engine.state == .loading { return "Loading…" }
        let raw = app.engine.loadedModelName ?? "No model"
        return raw.hasSuffix(".gguf") ? String(raw.dropLast(5)) : raw
    }

    private var telemetryRibbon: some View {
        Button {
            showTelemetry = true
        } label: {
            HStack(spacing: 16) {
                HStack(spacing: 4) {
                    Image(systemName: "gauge.with.needle")
                    Text(String(format: "%.1f tok/s", hub.snapshot.tokensPerSecond))
                }
                Text(String(format: "%.1f GB", hub.snapshot.footprintMB / 1024))
                if hub.snapshot.mtpActive {
                    Text("MTP \(Int(hub.snapshot.mtpAcceptance * 100))%")
                        .foregroundStyle(Theme.accent)
                }
                Spacer()
                Image(systemName: "chevron.up")
                    .font(.system(size: 9, weight: .semibold))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Theme.ink)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Toolbar pieces

    private var conversationMenu: some View {
        Menu {
            Button {
                app.chatStore.newConversation(skill: currentSkill)
            } label: {
                Label("New chat", systemImage: "plus")
            }
            Button {
                showBranches = true
            } label: {
                Label("Branches", systemImage: "arrow.triangle.branch")
            }
            ForEach(app.chatStore.conversations) { convo in
                Button {
                    app.chatStore.currentID = convo.id
                } label: {
                    Label(convo.title, systemImage: convo.id == app.chatStore.currentID ? "bubble.fill" : "bubble")
                }
            }
            Divider()
            Button {
                showSkills = true
            } label: {
                Label("Skills", systemImage: "person.crop.circle")
            }
            Button {
                showSettings = true
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
            if let current = app.chatStore.current {
                Button(role: .destructive) {
                    app.chatStore.delete(current)
                } label: {
                    Label("Delete this chat", systemImage: "trash")
                }
            }
        } label: {
            Image(systemName: "list.bullet")
        }
    }

    private var browserButton: some View {
        Button {
            showBrowser = true
        } label: {
            Image(systemName: "globe")
        }
    }

    private var muteButton: some View {
        Button {
            voiceMuted.toggle()
            if voiceMuted { speech.stop() }
        } label: {
            Image(systemName: voiceMuted ? "speaker.slash" : "speaker.wave.2")
                .foregroundStyle(voiceMuted ? Theme.textSecondary : Theme.accent)
        }
    }

    private var skillMenu: some View {
        Menu {
            ForEach(app.skillStore.skills) { skill in
                Button {
                    if var convo = app.chatStore.current {
                        convo.skillID = skill.id
                        app.chatStore.update(convo)
                    }
                } label: {
                    Label(skill.name, systemImage: skill.id == currentSkill.id ? "checkmark" : "person")
                }
            }
            Divider()
            Button {
                showSkills = true
            } label: {
                Label("Edit skills…", systemImage: "slider.horizontal.3")
            }
        } label: {
            Image(systemName: "person.crop.circle")
        }
    }

    // MARK: - Messages

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 10) {
                    if app.chatStore.current == nil {
                        emptyState
                    }
                    ForEach(Array((app.chatStore.current?.messages ?? []).enumerated()), id: \.element.id) { index, message in
                        MessageBubble(message: message)
                            .contextMenu {
                                Button {
                                    if let convo = app.chatStore.current {
                                        let fork = app.chatStore.branch(convo, at: index)
                                        _ = fork
                                    }
                                } label: {
                                    Label("Branch from here", systemImage: "arrow.turn.up.right")
                                }
                            }
                            .id(message.id)
                    }
                    if streaming {
                        StreamingBubble(text: streamingText)
                            .id(UUID())
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
            }
            .onChange(of: streamingText) { _ in
                withAnimation(.easeOut(duration: 0.12)) {
                    proxy.scrollTo(UUID(), anchor: .bottom)
                }
            }
            .onChange(of: streaming) { newValue in
                if !newValue {
                    if let last = app.chatStore.current?.messages.last {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "bubbles.and.sparkles")
                .font(.system(size: 44))
                .foregroundStyle(Theme.accentDim)
            Text("Ghost Milk")
                .font(.title2.bold())
            Text("Fully offline. Fully local. Nothing leaves this phone.")
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
            if app.engine.state != .ready && app.engine.state != .generating {
                VStack(spacing: 10) {
                    Text(app.engine.state == .failed
                         ? (app.engine.loadError ?? "Load failed")
                         : (app.engine.state == .loading
                            ? "Loading model…" + (app.engine.loadedModelName.map { " (" + $0 + ")" } ?? "")
                            : "No model loaded yet"))
                        .font(.footnote)
                        .foregroundStyle(app.engine.state == .failed ? Theme.danger : Theme.textSecondary)
                        .multilineTextAlignment(.center)
                    if app.engine.state != .loading {
                        Button {
                            showModels = true
                        } label: {
                            Label("Load a model", systemImage: "cpu")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 18)
                                .padding(.vertical, 10)
                                .background(Theme.accent.opacity(0.15), in: Capsule())
                                .overlay(Capsule().strokeBorder(Theme.accent.opacity(0.3), lineWidth: 1))
                                .foregroundStyle(Theme.accent)
                        }
                    }
                }
                .padding(.top, 6)
            }
        }
        .padding(.top, 80)
    }

    // MARK: - Input

    private var inputBar: some View {
        VStack(spacing: 6) {
            if let attachment {
                HStack(spacing: 8) {
                    if let ui = UIImage(data: attachment.data) {
                        Image(uiImage: ui)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 56, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Attached image")
                            .font(.caption)
                            .foregroundStyle(Theme.textPrimary)
                        Text(app.engine.visionReady
                             ? "will be encoded with the vision projector"
                             : "no vision projector loaded — it will be ignored")
                            .font(.caption2)
                            .foregroundStyle(app.engine.visionReady ? Theme.accentDim : Theme.danger)
                    }
                    Spacer()
                    Button {
                        self.attachment = nil
                        pickedItem = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                .padding(8)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            HStack(alignment: .bottom, spacing: 10) {
                PhotosPicker(selection: $pickedItem, matching: .images) {
                    Image(systemName: "photo")
                        .font(.system(size: 19))
                        .foregroundStyle(attachment == nil ? Theme.textSecondary : Theme.accent)
                }
                .disabled(streaming)

                TextField("Message", text: $draft, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($inputFocused)
                    .padding(.vertical, 7)
                    .foregroundStyle(Theme.textPrimary)
                    .submitLabel(.send)
                    .onSubmit { send() }

                if streaming {
                    Button {
                        app.engine.cancelGeneration()
                        speech.stop()
                    } label: {
                        Image(systemName: "stop.circle.fill")
                            .font(.system(size: 28))
                            .foregroundStyle(Theme.danger)
                    }
                } else {
                    Button {
                        send()
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 28))
                            .foregroundStyle(draft.isEmpty && attachment == nil
                                             ? Theme.textSecondary : Theme.accent)
                    }
                    .disabled(draft.isEmpty && attachment == nil || !engineReady)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Theme.cardStroke, lineWidth: 1))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.ink)
        .onChange(of: pickedItem) { item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    attachment = (name: UUID().uuidString + ".jpg", data: data)
                }
            }
        }
    }

    // MARK: - Sending

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || attachment != nil, !streaming, let convo = app.chatStore.current else { return }

        // Persist the attachment so the engine can hand it to the vision encoder.
        var imagePath: String? = nil
        if let attachment {
            let url = StatePaths.attachmentsDirectory.appendingPathComponent(attachment.name)
            try? attachment.data.write(to: url, options: .atomic)
            imagePath = attachment.name
        }
        draft = ""
        inputFocused = false
        streaming = true
        streamingText = ""
        let skill = currentSkill
        speech.stop()
        voiceFilter.reset()
        let speakingEnabled = !voiceMuted && (skill.speakReplies == true)

        Task { @MainActor in
            do {
                let turn = try await AgentLoop.run(
                    prompt: text,
                    imagePath: imagePath,
                    conversation: convo,
                    skill: skill,
                    registry: app.registry,
                    memory: app.memory,
                    engine: app.engine
                ) { token in
                    streamingText += token
                    if speakingEnabled, let delta = voiceFilter.speakableDelta(full: streamingText) {
                        speech.speakDelta(delta)
                    }
                }
                if speakingEnabled { speech.flush() }

                var updated = turn.conversation
                if updated.messages.first(where: { $0.role == .user }) != nil, updated.title == "New chat" {
                    updated.title = String(text.prefix(40))
                }
                updated.updatedAt = Date()
                app.chatStore.update(updated)

                // Warm Start: checkpoint the context for instant resume.
                if let save = await app.engine.checkpoint(conversation: updated) {
                    updated.stateFile = save.fileName
                    updated.stateTokenCount = save.tokenCount
                    updated.stateFingerprint = save.fingerprint
                    app.chatStore.update(updated)
                }
            } catch {
                speech.stop()
                let failMessage = ChatMessage(role: .assistant, content: "⚠️ " + (error.localizedDescription))
                var updated = app.chatStore.current ?? convo
                updated.messages.append(failMessage)
                app.chatStore.update(updated)
            }
            streaming = false
            streamingText = ""
        }
    }
}

// MARK: - Bubbles

struct MessageBubble: View {
    var message: ChatMessage

    var body: some View {
        HStack {
            if message.role == .user { Spacer(minLength: 40) }
            content
            if message.role != .user { Spacer(minLength: 40) }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch message.role {
        case .user:
            VStack(alignment: .trailing, spacing: 6) {
                if let imagePath = message.imagePath,
                   let ui = UIImage(contentsOfFile:
                        StatePaths.attachmentsDirectory.appendingPathComponent(imagePath).path) {
                    Image(uiImage: ui)
                        .resizable()
                        .scaledToFill()
                        .frame(maxHeight: 160)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Theme.accent.opacity(0.3), lineWidth: 1)
                        )
                }
                if !message.content.isEmpty {
                    Text(message.content)
                        .padding(12)
                        .background(Theme.accent.opacity(0.16),
                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Theme.accent.opacity(0.25), lineWidth: 1)
                        )
                        .foregroundStyle(Theme.textPrimary)
                }
            }
        case .tool:
            HStack(spacing: 6) {
                Image(systemName: "wrench.and.screwdriver.fill")
                    .font(.caption2)
                Text(message.toolName ?? "tool")
                    .font(.caption2.monospaced())
                Text(shortResult)
                    .font(.caption2)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Theme.card, in: Capsule())
            .foregroundStyle(Theme.accentDim)
        default:
            Text(message.content)
                .padding(12)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .foregroundStyle(Theme.textPrimary)
        }
    }

    private var shortResult: String {
        message.content
            .replacingOccurrences(of: "[tool result] " + (message.toolName ?? "") + ": ", with: "")
    }
}

struct StreamingBubble: View {
    var text: String

    var body: some View {
        HStack {
            HStack(alignment: .bottom, spacing: 2) {
                Text(text.isEmpty ? "…" : text)
                Image(systemName: "circle.fill")
                    .font(.system(size: 7))
                    .foregroundStyle(Theme.accent)
                    .opacity(text.isEmpty ? 1 : 0)
            }
            .padding(12)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .foregroundStyle(Theme.textPrimary)
            Spacer(minLength: 40)
        }
    }
}

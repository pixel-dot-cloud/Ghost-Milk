//
//  ContentView.swift
//  Ghost Milk
//

import SwiftUI

@MainActor
final class AppController: ObservableObject {
    let chatStore = ChatStore()
    let skillStore = SkillStore()
    let memory = MemoryStore()
    let settingsStore = SettingsStore()
    let modelStore = ModelStore()
    let engine = GhostEngine()
    /// One browser shared by the user and the agent: the agent opens pages in
    /// it, the user watches (and interacts with) the same instance live.
    let browser = BrowserCore()
    /// Bumped every time the agent opens a page, so the chat can surface the
    /// shared browser panel on its own.
    @Published var browserOpenRequest = 0

    init() {
        browser.onAgentNavigation = { [weak self] in
            Task { @MainActor in self?.browserOpenRequest += 1 }
        }
    }

    lazy var registry: ToolRegistry = {
        let registry = ToolRegistry(memory: memory, browser: browser)
        registry.webAccessAllowed = { [weak self] in
            self?.settingsStore.settings.webAccessEnabled ?? false
        }
        return registry
    }()

    func selectedProfile() -> ModelProfile {
        let id = settingsStore.settings.selectedModelProfileID
        return ModelProfile.defaultProfiles().first { $0.id == id }
            ?? ModelProfile.defaultProfiles()[0]
    }

    /// Loads the selected model's local GGUF if the engine is idle.
    func tryAutoLoad() async {
        let ok = await MainActor.run { engine.state == .empty || engine.state == .failed }
        guard ok else { return }
        let profile = selectedProfile()
        guard let file = modelStore.resolveModelFile(for: profile) else { return }
        let vision = settingsStore.settings.useVisionProjector
            ? modelStore.resolveVisionFile(for: profile) : nil
        await engine.load(settings: settingsStore.settings, modelFile: file, visionFile: vision)
    }
}

/// Chat is the whole app. The browser is a function of it: a button in the
/// toolbar, sliding up over the chat — and it slides up on its own when the
/// agent opens a page.
struct RootView: View {
    @EnvironmentObject var app: AppController

    var body: some View {
        ChatView()
    }
}

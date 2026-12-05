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

struct RootView: View {
    @EnvironmentObject var app: AppController

    var body: some View {
        TabView {
            ChatView()
                .tabItem { Label("Chat", systemImage: "bubble.left.and.text.bubble.right") }
            BrowserView()
                .tabItem { Label("Browser", systemImage: "globe") }
            ModelManagerView()
                .tabItem { Label("Models", systemImage: "cpu") }
            SkillsView()
                .tabItem { Label("Skills", systemImage: "person.crop.circle.badge.questionmark") }
            TelemetryView()
                .tabItem { Label("Telemetry", systemImage: "gauge.with.dots.needle.50percent") }
            SettingsView()
                .tabItem { Label("Settings", systemImage: "slider.horizontal.3") }
        }
        .tint(Theme.accent)
    }
}

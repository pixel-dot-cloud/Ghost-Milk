import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var app: AppController

    var body: some View {
        NavigationStack {
            Form {
                engineSection
                memorySection
                dangerSection
            }
            .scrollContentBackground(.hidden)
            .background(Theme.ink)
            .navigationTitle("Settings")
            .tint(Theme.accent)
        }
    }

    private var settingsBinding: Binding<EngineSettings> {
        Binding(
            get: { app.settingsStore.settings },
            set: { app.settingsStore.settings = $0 }
        )
    }

    private var engineSection: some View {
        Section("Engine") {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Context length")
                    Spacer()
                    Text(tokenLabel)
                        .foregroundStyle(Theme.textSecondary)
                        .font(.caption.monospacedDigit())
                }
                Slider(
                    value: Binding(
                        get: { Double(settingsBinding.wrappedValue.contextLength) },
                        set: { settingsBinding.wrappedValue.contextLength = Int($0) }
                    ),
                    in: 1024...32768,
                    step: 1024
                )
                Text("Changing context rebuilds the KV cache and re-prefills on the next turn.")
                    .font(.caption2)
                    .foregroundStyle(Theme.textSecondary)
            }
            Picker("Residency profile", selection: settingsBinding.residency) {
                ForEach(ResidencyProfile.allCases) { profile in
                    Text(profile.title).tag(profile)
                }
            }
            .pickerStyle(.menu)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Threads")
                    Spacer()
                    Text(String(settingsBinding.wrappedValue.threads))
                        .foregroundStyle(Theme.textSecondary)
                }
                Stepper("", value: settingsBinding.threads, in: 2...6)
                    .labelsHidden()
            }

            HStack {
                Text("Temperature (default)")
                Spacer()
                Text(String(format: "%.2f", settingsBinding.wrappedValue.temperature))
                    .foregroundStyle(Theme.textSecondary)
            }
            Slider(value: settingsBinding.temperature, in: 0...1.5, step: 0.05)

            Toggle("Vision projector (mmproj)", isOn: settingsBinding.useVisionProjector)

            Toggle("Web access for the agent (breaks anonymity)", isOn: Binding(
                get: { settingsBinding.wrappedValue.webAccessEnabled ?? false },
                set: { settingsBinding.wrappedValue.webAccessEnabled = $0 }
            ))
            .onChange(of: settingsBinding.wrappedValue.webAccessEnabled ?? false) { _ in }
            if settingsBinding.wrappedValue.webAccessEnabled == true {
                Text("While on, skills with the web tool can fetch pages over the network. Your requests leave this phone — a globe badge shows in the chat toolbar while it's active.")
                    .font(.caption2)
                    .foregroundStyle(Theme.danger)
            }

            Button {
                Task {
                    let profile = app.selectedProfile()
                    if let file = app.modelStore.resolveModelFile(for: profile) {
                        let vision = app.settingsStore.settings.useVisionProjector
                            ? app.modelStore.resolveVisionFile(for: profile) : nil
                        await app.engine.reload(
                            settings: app.settingsStore.settings,
                            modelFile: file,
                            visionFile: vision)
                    }
                }
            } label: {
                Label("Reload model with these settings", systemImage: "arrow.triangle.2.circlepath")
            }
        }
    }

    private var tokenLabel: String {
        let n = settingsBinding.wrappedValue.contextLength
        return n >= 1024 ? String(n / 1024) + "K tokens" : String(n) + " tokens"
    }

    private var memorySection: some View {
        Section("Memory (the rolling digest)") {
            if app.memory.facts.isEmpty {
                Text("Nothing remembered yet. Facts the model saves via its memory tool land here and ride along in every session.")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
            ForEach(app.memory.facts, id: \.self) { fact in
                HStack {
                    Text(fact).font(.footnote)
                    Spacer()
                    Button {
                        app.memory.forget(fact)
                    } label: {
                        Image(systemName: "minus.circle")
                            .foregroundStyle(Theme.danger)
                    }
                }
            }
        }
    }

    private var dangerSection: some View {
        Section("Wipe") {
            Button(role: .destructive) {
                app.chatStore.wipeAll()
            } label: {
                Label("Delete all conversations + checkpoints", systemImage: "trash")
            }
            Button(role: .destructive) {
                app.memory.wipeAll()
            } label: {
                Label("Wipe memory digest", systemImage: "eraser")
            }
            Button(role: .destructive) {
                app.skillStore.wipeAll()
            } label: {
                Label("Reset skills to built-ins", systemImage: "arrow.counterclockwise")
            }
        }
    }
}

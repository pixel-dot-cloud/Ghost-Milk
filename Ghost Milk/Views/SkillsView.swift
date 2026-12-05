import SwiftUI

struct SkillsView: View {
    @EnvironmentObject var app: AppController
    @State private var editingSkill: Skill?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text("A skill is a persona plus a system prompt plus tools — the agent's definition, stored locally as JSON you own.")
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                        .ghostCard()

                    ForEach(app.skillStore.skills) { skill in
                        Button {
                            editingSkill = skill
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(skill.name).font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Theme.textPrimary)
                                    if skill.isBuiltIn {
                                        Text("built-in")
                                            .font(.caption2)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Theme.accent.opacity(0.15), in: Capsule())
                                            .foregroundStyle(Theme.accent)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(Theme.textSecondary)
                                }
                                Text(skill.persona)
                                    .font(.caption)
                                    .foregroundStyle(Theme.textSecondary)
                                if !skill.enabledTools.isEmpty {
                                    Text("Tools: " + skill.enabledTools.sorted().joined(separator: ", "))
                                        .font(.caption2)
                                        .foregroundStyle(Theme.accentDim)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .ghostCard()
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            if !skill.isBuiltIn {
                                Button(role: .destructive) {
                                    app.skillStore.delete(skill)
                                } label: {
                                    Label("Delete skill", systemImage: "trash")
                                }
                            }
                        }
                    }

                    Button {
                        editingSkill = Skill(name: "New Skill", persona: "", systemPrompt: "", temperature: 0.8)
                    } label: {
                        Label("Create skill", systemImage: "plus")
                            .frame(maxWidth: .infinity)
                            .ghostCard()
                            .foregroundStyle(Theme.accent)
                    }
                    .buttonStyle(.plain)
                }
                .padding(12)
            }
            .background(Theme.ink)
            .navigationTitle("Skills")
        }
        .sheet(item: $editingSkill) { skill in
            SkillEditorView(skill: skill)
                .environmentObject(app)
        }
    }
}

struct SkillEditorView: View {
    @EnvironmentObject var app: AppController
    @Environment(\.dismiss) private var dismiss
    @State var skill: Skill

    var body: some View {
        NavigationStack {
            Form {
                Section("Identity") {
                    TextField("Name", text: $skill.name)
                    TextField("Persona (one line)", text: $skill.persona)
                }
                Section("System prompt") {
                    TextEditor(text: $skill.systemPrompt)
                        .frame(minHeight: 140)
                        .font(.footnote.monospaced())
                }
                Section("Tools") {
                    ForEach(ToolRegistry.allToolIDs, id: \.self) { toolID in
                        Toggle(toolID, isOn: Binding(
                            get: { skill.enabledTools.contains(toolID) },
                            set: { on in
                                if on { skill.enabledTools.insert(toolID) }
                                else { skill.enabledTools.remove(toolID) }
                            }
                        ))
                    }
                }
                Section("Voice") {
                    Toggle("Read replies aloud", isOn: Binding(
                        get: { skill.speakReplies ?? false },
                        set: { skill.speakReplies = $0 }
                    ))
                }
                Section("Sampling") {
                    HStack {
                        Text("Temperature")
                        Spacer()
                        Text(String(format: "%.2f", skill.temperature))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Slider(value: $skill.temperature, in: 0...1.5, step: 0.05)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.ink)
            .navigationTitle(skill.isBuiltIn ? "Edit skill" : "New skill")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        app.skillStore.save(skill)
                        dismiss()
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

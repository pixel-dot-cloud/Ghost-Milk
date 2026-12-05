import SwiftUI

struct ModelManagerView: View {
    @EnvironmentObject var app: AppController

    @State private var repoFiles: [ModelStore.RepoFile] = []
    @State private var repoError: String?
    @State private var fetchingRepo = false
    @State private var showImporter = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    profilesSection
                    localSection
                    repoSection
                }
                .padding(12)
            }
            .background(Theme.ink)
            .navigationTitle("Models")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showImporter = true
                    } label: {
                        Label("Import GGUF", systemImage: "square.and.arrow.down")
                    }
                }
            }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.data]) { result in
                if case .success(let url) = result {
                    if app.modelStore.importModel(from: url) {
                        repoError = nil
                    } else {
                        repoError = "Import failed — make sure it's a .gguf file"
                    }
                }
            }
        }
    }

    private var selectedID: String { app.settingsStore.settings.selectedModelProfileID }

    // MARK: - Profiles

    private var profilesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Model profiles").font(.headline).foregroundStyle(Theme.textPrimary)
            ForEach(ModelProfile.defaultProfiles()) { profile in
                Button {
                    app.settingsStore.settings.selectedModelProfileID = profile.id
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(profile.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.textPrimary)
                                .multilineTextAlignment(.leading)
                            Text(profile.repoID)
                                .font(.caption2)
                                .foregroundStyle(Theme.textSecondary)
                        }
                        Spacer()
                        if profile.id == selectedID {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Theme.accent)
                        }
                    }
                    .ghostCard()
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Local files

    private var localSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("On this phone").font(.headline).foregroundStyle(Theme.textPrimary)
            if app.modelStore.localFiles.isEmpty {
                Text("No GGUF files yet. Download below or import one from the Files app — the anonymous path, zero network after install.")
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
                    .ghostCard()
            }
            ForEach(app.modelStore.localFiles) { file in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(file.fileName)
                            .font(.subheadline.monospaced())
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: file.sizeBytes, countStyle: .file))
                            .font(.caption2)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    HStack(spacing: 6) {
                        if file.isMTP { tag("MTP draft head", color: Theme.accent) }
                        if file.isVision { tag("vision projector", color: Theme.accentDim) }
                        if !file.isMTP && !file.isVision { tag("base weights", color: Theme.textSecondary) }
                        Spacer()
                        if app.engine.loadedModelName == file.fileName {
                            Button(role: .destructive) {
                                Task { await app.engine.unload() }
                            } label: {
                                Text("Unload").font(.caption.bold())
                            }
                            .buttonStyle(.bordered)
                        } else {
                            Button {
                                Task {
                                    let profile = app.selectedProfile()
                                    let vision = app.settingsStore.settings.useVisionProjector
                                        ? app.modelStore.resolveVisionFile(for: profile) : nil
                                    await app.engine.load(
                                        settings: app.settingsStore.settings,
                                        modelFile: file,
                                        visionFile: vision)
                                }
                            } label: {
                                Text(app.engine.state == .loading ? "Loading…" : "Load")
                                    .font(.caption.bold())
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(app.engine.state == .loading)
                        }
                    }
                }
                .ghostCard()
            }
            ForEach(app.modelStore.downloads.filter { $0.state != "done" }) { item in
                HStack {
                    Text(item.fileName).font(.caption.monospaced()).lineLimit(1)
                    Spacer()
                    if item.totalBytes > 0 {
                        ProgressView(value: Double(item.downloadedBytes), total: Double(item.totalBytes))
                            .frame(width: 110)
                    }
                    Text(item.state).font(.caption2).foregroundStyle(Theme.textSecondary)
                    if item.state == "downloading" {
                        Button("Pause") { app.modelStore.pauseDownload(item: item) }
                            .font(.caption2)
                    }
                    Button(role: .destructive) {
                        app.modelStore.deleteDownload(item: item)
                    } label: {
                        Image(systemName: "trash").font(.caption2)
                    }
                }
                .padding(.horizontal, 12)
            }
        }
    }

    private func tag(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }

    // MARK: - Repo browser

    private var repoSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Hugging Face repo").font(.headline).foregroundStyle(Theme.textPrimary)
                Spacer()
                Button {
                    Task { await fetchRepo() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(fetchingRepo)
            }
            if let profile = app.modelStore.resolveProfile(id: selectedID) {
                Text(profile.repoID)
                    .font(.caption2)
                    .foregroundStyle(Theme.textSecondary)
            }
            if fetchingRepo {
                ProgressView().frame(maxWidth: .infinity)
            }
            if let repoError {
                Text(repoError).font(.footnote).foregroundStyle(Theme.danger)
            }
            ForEach(repoFiles) { file in
                let downloaded = app.modelStore.localFiles.contains { $0.fileName == file.name }
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.name)
                            .font(.caption.monospaced())
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                        Text(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file))
                            .font(.caption2)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    if downloaded {
                        Image(systemName: "checkmark")
                            .foregroundStyle(Theme.accent)
                    } else {
                        Button("Get") {
                            app.modelStore.startDownload(
                                repoID: app.modelStore.resolveProfile(id: selectedID)?.repoID ?? "",
                                fileName: file.name)
                        }
                        .buttonStyle(.bordered)
                        .font(.caption.bold())
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
            }
            Text("The MTP twin (file name contains MTP) embeds the draft head — pick it to run with MTP speculative decoding.")
                .font(.caption2)
                .foregroundStyle(Theme.textSecondary)
        }
        .onAppear { if repoFiles.isEmpty { Task { await fetchRepo() } } }
        .onAppear { Task { await app.tryAutoLoad() } }
    }

    private func fetchRepo() async {
        guard let profile = app.modelStore.resolveProfile(id: selectedID) else { return }
        fetchingRepo = true
        do {
            repoFiles = try await app.modelStore.listRepoFiles(repoID: profile.repoID)
            repoError = nil
        } catch {
            repoError = "Could not reach Hugging Face (" + error.localizedDescription + ") — use the Files import path instead."
        }
        fetchingRepo = false
    }
}

extension ModelStore {
    func resolveProfile(id: String) -> ModelProfile? {
        ModelProfile.defaultProfiles().first { $0.id == id }
    }
}

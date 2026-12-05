import Foundation

/// Lists GGUF files in a Hugging Face repo, downloads them (resumable) or
/// imports them from the Files app, and surfaces what's available locally.
struct LocalModelFile: Identifiable, Equatable {
    var id: String { fileName }
    var fileName: String
    var sizeBytes: Int64
    var isMTP: Bool { fileName.uppercased().contains("MTP") }
    var isVision: Bool { fileName.lowercased().contains("mmproj") }
}

final class ModelStore: ObservableObject {
    struct RepoFile: Codable, Identifiable {
        var id: String { path }
        var path: String
        var size: Int64

        var name: String { (path as NSString).lastPathComponent }
    }

    @Published var downloads: [DownloadItem] = []
    @Published var localFiles: [LocalModelFile] = []

    struct DownloadItem: Codable, Identifiable {
        var id: String { repoID + "/" + fileName }
        var repoID: String
        var fileName: String
        var totalBytes: Int64
        var downloadedBytes: Int64
        var state: String // queued | downloading | paused | done | failed
    }

    private let downloadStore = JSONFileStore<[DownloadItem]>("downloads.json")
    private var activeDownload: URLSessionDownloadTask?

    init() {
        downloads = downloadStore.load() ?? []
        refreshLocalFiles()
    }

    // MARK: - Repo listing

    func listRepoFiles(repoID: String) async throws -> [RepoFile] {
        let endpoint = "https://huggingface.co/api/models/" + repoID + "/tree/main"
        guard let url = URL(string: endpoint) else { return [] }
        let (data, _) = try await URLSession.shared.data(from: url)
        struct Entry: Decodable {
            var path: String
            var size: Int64?
        }
        let entries = try JSONDecoder().decode([Entry].self, from: data)
        return entries
            .filter { $0.path.lowercased().hasSuffix(".gguf") }
            .map { RepoFile(path: $0.path, size: $0.size ?? 0) }
            .sorted { $0.name < $1.name }
    }

    /// Direct download URL for a file in a repo.
    static func fileURL(repoID: String, fileName: String) -> URL {
        URL(string: "https://huggingface.co/" + repoID + "/resolve/main/" + fileName)!
    }

    // MARK: - Downloading

    func startDownload(repoID: String, fileName: String) {
        guard !downloads.contains(where: { $0.repoID == repoID && $0.fileName == fileName }) ||
              downloads.first(where: { $0.repoID == repoID && $0.fileName == fileName })?.state == "failed"
        else { return }

        var item = downloads.first(where: { $0.repoID == repoID && $0.fileName == fileName })
            ?? DownloadItem(repoID: repoID, fileName: fileName, totalBytes: 0, downloadedBytes: 0, state: "queued")
        item.state = "downloading"
        upsert(item)

        let delegate = DownloadDelegate()
        delegate.onProgress = { [weak self] bytes, total in
            guard let self else { return }
            if let idx = self.downloads.firstIndex(where: { $0.id == item.id }) {
                self.downloads[idx].downloadedBytes = bytes
                self.downloads[idx].totalBytes = max(total, self.downloads[idx].totalBytes)
                self.downloads[idx].state = "downloading"
            }
        }
        delegate.onFinish = { [weak self] fileURL, resumeData, error in
            guard let self else { return }
            if let fileURL {
                let dest = StatePaths.modelsDirectory.appendingPathComponent(fileName)
                try? FileManager.default.removeItem(at: dest)
                try? FileManager.default.moveItem(at: fileURL, to: dest)
                if let idx = self.downloads.firstIndex(where: { $0.id == item.id }) {
                    self.downloads[idx].state = "done"
                    self.downloads[idx].downloadedBytes = self.downloads[idx].totalBytes
                }
            } else if let resumeData {
                // Persist resume data so the download can continue after relaunch.
                let resumeURL = StatePaths.modelsDirectory.appendingPathComponent(fileName + ".resumedata")
                try? resumeData.write(to: resumeURL)
                if let idx = self.downloads.firstIndex(where: { $0.id == item.id }) {
                    self.downloads[idx].state = "paused"
                }
            } else {
                if let idx = self.downloads.firstIndex(where: { $0.id == item.id }) {
                    self.downloads[idx].state = "failed"
                }
            }
            _ = error
            self.downloadStore.save(self.downloads)
            self.refreshLocalFiles()
        }

        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        var request = URLRequest(url: Self.fileURL(repoID: repoID, fileName: fileName))

        // Resume from persisted resume data if present.
        let resumeURL = StatePaths.modelsDirectory.appendingPathComponent(fileName + ".resumedata")
        if let resumeData = try? Data(contentsOf: resumeURL) {
            activeDownload = session.downloadTask(withResumeData: resumeData)
            try? FileManager.default.removeItem(at: resumeURL)
        } else {
            activeDownload = session.downloadTask(with: request)
        }
        _ = request
        activeDownload?.resume()
    }

    func pauseDownload(item: DownloadItem) {
        activeDownload?.cancel(byProducingResumeData: { resumeData in
            if let resumeData {
                let url = StatePaths.modelsDirectory.appendingPathComponent(item.fileName + ".resumedata")
                try? resumeData.write(to: url)
            }
        })
        if let idx = downloads.firstIndex(where: { $0.id == item.id }) {
            downloads[idx].state = "paused"
            downloadStore.save(downloads)
        }
    }

    func deleteDownload(item: DownloadItem) {
        let dest = StatePaths.modelsDirectory.appendingPathComponent(item.fileName)
        try? FileManager.default.removeItem(at: dest)
        try? FileManager.default.removeItem(
            at: StatePaths.modelsDirectory.appendingPathComponent(item.fileName + ".resumedata"))
        downloads.removeAll { $0.id == item.id }
        downloadStore.save(downloads)
        refreshLocalFiles()
    }

    // MARK: - Files-app import (the anonymous path: no network ever)

    func importModel(from url: URL) -> Bool {
        let name = (url.lastPathComponent as NSString).lastPathComponent
        guard name.lowercased().hasSuffix(".gguf") else { return false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let dest = StatePaths.modelsDirectory.appendingPathComponent(name)
        do {
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.copyItem(at: url, to: dest)
            refreshLocalFiles()
            return true
        } catch {
            return false
        }
    }

    // MARK: - Local inventory

    func refreshLocalFiles() {
        let fm = FileManager.default
        let contents = (try? fm.contentsOfDirectory(at: StatePaths.modelsDirectory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        var files: [LocalModelFile] = []
        for url in contents where url.pathExtension.lowercased() == "gguf" {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            files.append(LocalModelFile(fileName: url.lastPathComponent, sizeBytes: Int64(size)))
        }
        localFiles = files.sorted { $0.fileName < $1.fileName }
    }

    /// Resolves a model profile to the GGUF file the engine should load.
    /// Preference: an MTP twin (it embeds the draft head) over the plain file.
    func resolveModelFile(for profile: ModelProfile) -> LocalModelFile? {
        let matching = localFiles.filter { file in
            file.fileName.uppercased().contains(profile.basePattern.uppercased())
        }
        if let mtpPattern = profile.mtpPattern {
            if let mtp = matching.first(where: { $0.fileName.uppercased().contains(mtpPattern.uppercased()) && $0.isMTP }) {
                return mtp
            }
        }
        return matching.first
    }

    func resolveVisionFile(for profile: ModelProfile) -> LocalModelFile? {
        localFiles.first { $0.isVision }
    }

    private func upsert(_ item: DownloadItem) {
        if let idx = downloads.firstIndex(where: { $0.id == item.id }) {
            downloads[idx] = item
        } else {
            downloads.append(item)
        }
        downloadStore.save(downloads)
    }
}

/// URLSession delegate that reports progress and hands back resume data.
final class DownloadDelegate: NSObject, URLSessionDownloadDelegate {
    var onProgress: ((Int64, Int64) -> Void)?
    var onFinish: ((URL?, Data?, Error?) -> Void)?

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        onProgress?(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        onFinish?(location, nil, nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let resume = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        onFinish?(nil, resume, error)
    }
}

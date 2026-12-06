import SwiftUI
import WebKit

/// A real in-app browser: rendered pages with JavaScript, an address bar that
/// also takes search queries, history navigation and a live progress bar.
final class BrowserCore: NSObject, ObservableObject, WKNavigationDelegate {
    let webView: WKWebView = {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.allowsBackForwardNavigationGestures = true
        return wv
    }()

    @Published var address = "https://duckduckgo.com"
    @Published var progress: Double = 1.0
    @Published var canBack = false
    @Published var canForward = false

    override init() {
        super.init()
        webView.navigationDelegate = self
        webView.addObserver(self, forKeyPath: "estimatedProgress", options: [.new], context: nil)
    }

    deinit {
        webView.removeObserver(self, forKeyPath: "estimatedProgress")
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                               change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        if keyPath == "estimatedProgress" {
            DispatchQueue.main.async {
                self.progress = self.webView.estimatedProgress
                self.refreshNavState()
            }
        } else {
            super.observeValue(forKeyPath: keyPath, of: object, change: change, context: context)
        }
    }

    /// URL bar accepts a full URL, a bare domain, or a search query.
    func load(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let urlString: String
        if let url = URL(string: text), url.scheme != nil {
            urlString = text
        } else if text.contains(".") && !text.contains(" ") {
            urlString = "https://" + text
        } else {
            let query = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? text
            urlString = "https://duckduckgo.com/?q=" + query
        }
        if let url = URL(string: urlString) {
            webView.load(URLRequest(url: url))
        }
    }

    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }
    func reload() { webView.reload() }

    private func refreshNavState() {
        canBack = webView.canGoBack
        canForward = webView.canGoForward
    }

    // MARK: - Shared-browser reads (the agent drives this same webview)

    private var navToken = 0
    private var pendingRead: (token: Int, continuation: CheckedContinuation<String, Error>)?
    /// Optional hook, set by the app, fired when the agent opens a page —
    /// lets the chat surface the shared browser panel.
    var onAgentNavigation: (() -> Void)?

    /// Opens a URL in the shared webview (the user watching the Browser tab
    /// sees it live) and returns the page's rendered text for the agent.
    func openAndRead(_ raw: String) async throws -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ToolError.missingArgument("url") }
        let urlString: String
        if let url = URL(string: text), url.scheme != nil {
            urlString = text
        } else if text.contains(".") && !text.contains(" ") {
            urlString = "https://" + text
        } else {
            let query = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? text
            urlString = "https://duckduckgo.com/?q=" + query
        }
        guard let url = URL(string: urlString) else { throw ToolError.missingArgument("url (unparsable)") }

        let target = url
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.main.async {
                self.onAgentNavigation?()
                self.navToken += 1
                let token = self.navToken
                self.pendingRead = (token, continuation)
                self.webView.load(URLRequest(url: target))
                // Timeout: hand back whatever has rendered so far.
                DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
                    guard self.navToken == token,
                          let pending = self.pendingRead, pending.token == token else { return }
                    self.pendingRead = nil
                    self.readRenderedText { body in
                        pending.continuation.resume(returning: body.isEmpty
                            ? "(page did not finish loading in 30s)" : body)
                    }
                }
            }
        }
    }

    private func readRenderedText(_ completion: @escaping (String) -> Void) {
        webView.evaluateJavaScript("document.body.innerText") { result, _ in
            let text = (result as? String) ?? ""
            completion(String(text.prefix(8000)))
        }
    }

    /// Renders the current viewport to a JPEG the vision encoder can consume —
    /// this is how the model sees a page, animation frame included.
    func snapshotData() async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.main.async {
                let config = WKSnapshotConfiguration()
                self.webView.takeSnapshot(with: config) { image, error in
                    if let image, let data = image.jpegData(compressionQuality: 0.75) {
                        continuation.resume(returning: data)
                    } else {
                        continuation.resume(throwing: error ?? ToolError.notFound)
                    }
                }
            }
        }
    }

    private func resolvePendingRead() {
        guard let pending = pendingRead else { return }
        pendingRead = nil
        readRenderedText { body in
            pending.continuation.resume(returning: body.isEmpty ? "(empty page)" : body)
        }
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        DispatchQueue.main.async {
            self.address = webView.url?.absoluteString ?? self.address
            self.refreshNavState()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        DispatchQueue.main.async {
            self.address = webView.url?.absoluteString ?? self.address
            self.refreshNavState()
            self.resolvePendingRead()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        DispatchQueue.main.async {
            if let pending = self.pendingRead {
                self.pendingRead = nil
                pending.continuation.resume(throwing: error)
            }
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(.allow)
    }
}

struct BrowserView: View {
    @EnvironmentObject var app: AppController

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                addressBar
                if app.browser.progress < 1 {
                    ProgressView(value: app.browser.progress)
                        .tint(Theme.accent)
                        .frame(height: 2)
                }
                WebViewHost(core: app.browser)
                    .ignoresSafeArea(edges: .bottom)
            }
            .background(Theme.ink)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        app.browser.goBack()
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .disabled(!app.browser.canBack)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        app.browser.goForward()
                    } label: {
                        Image(systemName: "chevron.right")
                    }
                    .disabled(!app.browser.canForward)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        app.browser.reload()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .onAppear {
                if app.browser.webView.url == nil {
                    app.browser.load(app.browser.address)
                }
            }
        }
    }

    private var addressBar: some View {
        HStack(spacing: 8) {
            Image(systemName: app.browser.progress < 1 ? "network" : "lock")
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
            TextField("Search or enter address", text: Binding(
                get: { app.browser.address },
                set: { app.browser.address = $0 }
            ), axis: .horizontal)
                .font(.footnote)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .submitLabel(.go)
                .onSubmit { app.browser.load(app.browser.address) }
                .foregroundStyle(Theme.textPrimary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

struct WebViewHost: UIViewRepresentable {
    let core: BrowserCore

    func makeUIView(context: Context) -> WKWebView {
        core.webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

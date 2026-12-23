import SwiftUI
import WebKit

/// User-initiated, in-app inspection for JavaScript-rendered public pages.
/// It reports DOM/player indicators only; it never reads media URLs or tokens.
struct WebPageInspectionView: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var status = "Loading page…"

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                WebPageWebView(url: url, status: $status)
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .padding(.bottom, 8)
            }
            .navigationTitle("Page inspection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct WebPageWebView: UIViewRepresentable {
    let url: URL
    @Binding var status: String

    func makeCoordinator() -> Coordinator { Coordinator(url: url, status: $status) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        private let site: String?
        @Binding private var status: String

        init(url: URL, status: Binding<String>) {
            site = Self.site(url)
            _status = status
        }

        /// The host without "www.", so a site's usual redirect to or from www still loads.
        private static func site(_ url: URL) -> String? {
            guard let host = url.host?.lowercased() else { return nil }
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let script = """
            (() => {
              const videoCount = document.querySelectorAll('video').length;
              const iframeCount = document.querySelectorAll('iframe').length;
              const text = document.documentElement.innerHTML.toLowerCase();
              const players = ['video.js','jwplayer','shaka-player','dashjs','hls.js','plyr','clappr']
                .filter(name => text.includes(name));
              return { videoCount, iframeCount, players };
            })()
            """
            webView.evaluateJavaScript(script) { [weak self] result, error in
                guard let self else { return }
                if error != nil {
                    self.status = "Page loaded; player indicators could not be inspected."
                    return
                }
                guard let values = result as? [String: Any] else {
                    self.status = "Page loaded; no inspection data was available."
                    return
                }
                let videos = values["videoCount"] as? Int ?? 0
                let frames = values["iframeCount"] as? Int ?? 0
                let players = values["players"] as? [String] ?? []
                self.status = "Video elements: \(videos) · Embedded frames: \(frames) · Player hints: \(players.isEmpty ? "none detected" : players.joined(separator: ", "))"
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            status = "Page load failed: \(error.localizedDescription)"
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            status = "Page load failed: \(error.localizedDescription)"
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            // Embedded frames often use another host; only the page itself must stay on the site.
            if let frame = navigationAction.targetFrame, !frame.isMainFrame {
                decisionHandler(.allow)
                return
            }
            guard let target = navigationAction.request.url,
                  ["http", "https"].contains(target.scheme?.lowercased() ?? ""),
                  Self.site(target) == site else {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}

import SwiftUI
import WebKit

// A separate, temporary web session for the current server's plugins and
// administration pages. Web login is independent of the native GraphQL key.
struct StashWebView: View {
    let home: URL
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.stashMediaAllowed) private var allowed
    @StateObject private var session = StashWebSession()

    private var active: Bool { allowed && phase == .active }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button { session.web.goBack() } label: {
                    Image(systemName: "chevron.left").frame(width: 44, height: 44)
                }
                .accessibilityLabel("后退")
                .disabled(!session.canGoBack)
                Button { session.web.goForward() } label: {
                    Image(systemName: "chevron.right").frame(width: 44, height: 44)
                }
                .accessibilityLabel("前进")
                .disabled(!session.canGoForward)
                Text(home.host ?? "Stash").lineLimit(1).font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity)
                Button { session.reload(home) } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 44, height: 44)
                }
                .accessibilityLabel("重新加载")
                Button("完成") { dismiss() }.frame(minWidth: 52, minHeight: 44)
            }
            .padding(.horizontal, 8)
            .background(SFTheme.surface)
            if session.loading { ProgressView().progressViewStyle(.linear) }
            if let reason = session.failure {
                HStack {
                    Text(reason).font(.footnote).foregroundColor(SFTheme.muted)
                    Spacer()
                    Button("首页") { session.open(home) }
                }
                .padding(12)
            }
            WebSurface(web: session.web)
                .opacity(active ? 1 : 0)
        }
        .background(SFTheme.canvas)
        .onAppear {
            if active { session.open(home) }
            else { session.suspend(true) }
        }
        .onChange(of: active) { active in
            session.suspend(!active)
            if active && !session.started { session.open(home) }
        }
        .onDisappear {
            session.suspend(true)
            session.web.stopLoading()
        }
    }
}

private struct WebSurface: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

@MainActor
private final class StashWebSession: NSObject, ObservableObject, WKNavigationDelegate {
    let web: WKWebView
    @Published var failure: String?
    @Published var loading = false
    @Published var canGoBack = false
    @Published var canGoForward = false
    private var origin: URL?
    var started: Bool { origin != nil }
    private var observations: [NSKeyValueObservation] = []

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        web.navigationDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.isOpaque = false
        web.underPageBackgroundColor = UIColor(SFTheme.canvas)
        observations = [
            web.observe(\.canGoBack) { [weak self] view, _ in self?.canGoBack = view.canGoBack },
            web.observe(\.canGoForward) { [weak self] view, _ in self?.canGoForward = view.canGoForward },
            web.observe(\.isLoading) { [weak self] view, _ in self?.loading = view.isLoading }
        ]
    }

    func suspend(_ value: Bool) {
        if value { web.pauseAllMediaPlayback(completionHandler: nil) }
        web.setAllMediaPlaybackSuspended(value, completionHandler: nil)
    }

    func open(_ home: URL) {
        failure = nil
        origin = home
        web.load(URLRequest(url: home))
    }

    func reload(_ home: URL) {
        failure = nil
        if web.url == nil { open(home) } else { web.reload() }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.targetFrame?.isMainFrame == false {
            decisionHandler(.allow)
            return
        }
        guard let origin, let next = navigationAction.request.url,
              next.scheme == origin.scheme, next.host == origin.host, next.port == origin.port else {
            decisionHandler(.cancel)
            failure = "此窗口仅打开当前 Stash 服务器的网页。"
            return
        }
        if navigationAction.targetFrame == nil {
            decisionHandler(.cancel)
            webView.load(navigationAction.request)
            return
        }
        failure = nil
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { failure = "无法打开网页，请检查服务器连接。" }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { failure = "网页加载失败，请重试。" }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        failure = "网页已停止运行，请重新加载。"
    }
}

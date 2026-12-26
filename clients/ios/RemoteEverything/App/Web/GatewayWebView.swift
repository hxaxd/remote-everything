import SwiftUI
import UIKit
import WebKit

final class WebViewHandle: ObservableObject {

    enum Phase: Equatable {
        case loading
        case loaded
        case failed
    }

    @Published var canGoBack = false
    @Published var phase: Phase = .loading

    weak var webView: WKWebView?
    var onReload: ((URL) -> Void)?
    var onUserAgent: ((WebUserAgent) -> Void)?
    var onReloadPage: (() -> Void)?

    func attach(_ webView: WKWebView) {
        self.webView = webView
    }

    func goBack() {
        webView?.goBack()
    }

    func load(_ url: URL) {
        phase = .loading
        if let onReload {
            onReload(url)
        } else {
            webView?.load(URLRequest(url: url))
        }
    }

    func reloadPage() {
        phase = .loading
        onReloadPage?()
    }

    func setUserAgent(_ mode: WebUserAgent) {
        onUserAgent?(mode)
    }
}

// Preserve the same WebView across rotations. Only a renderer crash rebuilds the page.
struct GatewayWebView: UIViewRepresentable {

    let target: WebTarget
    let storageIdentifier: UUID
    let handle: WebViewHandle
    let interfaceStyle: UIUserInterfaceStyle
    let prefs: WebAppPrefs
    let onProcessTerminated: () -> Void
    let onNotice: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            target: target,
            handle: handle,
            onProcessTerminated: onProcessTerminated,
            onNotice: onNotice
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: storageIdentifier)
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.allowsInlineMediaPlayback = true
        configuration.userContentController.add(
            context.coordinator.downloads.blobRelay,
            name: WebDownloads.blobMessageName
        )
        configuration.userContentController.add(context.coordinator.paintRelay, name: Coordinator.paintMessageName)
        configuration.userContentController.addUserScript(WKUserScript(
            source: Coordinator.firstPaintScript, injectionTime: .atDocumentStart, forMainFrameOnly: true
        ))
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.overrideUserInterfaceStyle = interfaceStyle
        webView.isOpaque = true
        webView.backgroundColor = .white
        webView.scrollView.backgroundColor = .white
        handle.attach(webView)
        handle.onReload = { [weak coordinator = context.coordinator] url in
            coordinator?.load(url, force: true)
        }
        handle.onReloadPage = { [weak coordinator = context.coordinator] in
            coordinator?.reloadPage()
        }
        handle.onUserAgent = { [weak coordinator = context.coordinator] mode in
            coordinator?.applyUserAgent(mode, reload: true)
        }
        context.coordinator.webView = webView
        context.coordinator.coverInitialPage(webView)
        context.coordinator.rememberDefaultUserAgent()
        context.coordinator.applyUserAgent(prefs.userAgent, reload: false)
        context.coordinator.load(target.url)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        webView.overrideUserInterfaceStyle = interfaceStyle
        context.coordinator.update(target: target)
        context.coordinator.update(prefs: prefs)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.closePopup()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: WebDownloads.blobMessageName)
        webView.configuration.userContentController.removeScriptMessageHandler(forName: Coordinator.paintMessageName)
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let downloads: WebDownloads
        static let paintMessageName = "RemoteEverythingPaint"
        static let firstPaintScript: String = {
            #if SWIFT_PACKAGE
            let bundle = Bundle.module
            #else
            let bundle = Bundle.main
            #endif
            let url = bundle.url(forResource: "FirstPaint", withExtension: "js")!
            return try! String(contentsOf: url, encoding: .utf8)
        }()

        private var handler: GatewayChallengeHandler { didSet { downloads.handler = handler } }
        private let handle: WebViewHandle
        private let onProcessTerminated: () -> Void
        private(set) var loadedURL: URL?
        weak var webView: WKWebView?
        private var popup: WKWebView?
        private var popupClose: UIButton?
        private var initialLoading: UIView?
        private var popupLoading: UIView?
        private var loadTimeout: Timer?

        func coverInitialPage(_ webView: WKWebView) {
            initialLoading?.removeFromSuperview()
            initialLoading = Self.loadingSurface(in: webView)
        }

        private func revealInitialPage(_ webView: WKWebView) {
            if webView === self.webView { cancelLoadTimeout() }
            if webView === popup {
                popupLoading?.removeFromSuperview()
                popupLoading = nil
            } else if webView === self.webView {
                initialLoading?.removeFromSuperview()
                initialLoading = nil
            }
        }

        private static func loadingSurface(in webView: WKWebView) -> UIView {
            let surface = UIView(frame: webView.bounds)
            surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            surface.backgroundColor = UIColor { traits in
                UIColor(Theme(traits.userInterfaceStyle == .dark ? .dark : .light).bg)
            }
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            let label = UILabel()
            label.text = l10n(MessageKeys.WEB_LOADING)
            label.font = .preferredFont(forTextStyle: .body)
            label.adjustsFontForContentSizeCategory = true
            label.textColor = .secondaryLabel
            let content = UIStackView(arrangedSubviews: [spinner, label])
            content.axis = .vertical
            content.alignment = .center
            content.spacing = 16
            content.translatesAutoresizingMaskIntoConstraints = false
            surface.addSubview(content)
            NSLayoutConstraint.activate([
                content.centerXAnchor.constraint(equalTo: surface.centerXAnchor),
                content.centerYAnchor.constraint(equalTo: surface.centerYAnchor)
            ])
            webView.addSubview(surface)
            return surface
        }

        func closePopup() {
            popup?.stopLoading()
            popup?.navigationDelegate = nil
            popup?.uiDelegate = nil
            popup?.removeFromSuperview()
            popupClose?.removeFromSuperview()
            popupLoading?.removeFromSuperview()
            popupLoading = nil
            popup = nil
            popupClose = nil
        }

        private var appliedUserAgent: WebUserAgent?
        private var defaultUserAgent: String?
        lazy var paintRelay = ScriptMessageRelay { [weak self] message in
            guard message.frameInfo.isMainFrame, message.body as? String == "painted",
                  let webView = message.webView else { return }
            self?.revealInitialPage(webView)
        }

        init(
            target: WebTarget,
            handle: WebViewHandle,
            onProcessTerminated: @escaping () -> Void,
            onNotice: @escaping (String) -> Void
        ) {
            self.handler = target.handler
            self.downloads = WebDownloads(handler: target.handler, onNotice: onNotice)
            self.handle = handle
            self.onProcessTerminated = onProcessTerminated
        }

        func update(target: WebTarget) {
            handler = target.handler
        }

        func update(prefs: WebAppPrefs) {
            applyUserAgent(prefs.userAgent, reload: false)
        }

        // Navigation callbacks publish the phase after SwiftUI finishes creating this view.
        func load(_ url: URL, force: Bool = false) {
            guard force || loadedURL != url else { return }
            loadedURL = url
            if let webView { coverInitialPage(webView) }
            webView?.load(URLRequest(url: url))
            if let webView { startLoadTimeout(in: webView) }
        }

        func reloadPage() {
            guard let webView else { return }
            coverInitialPage(webView)
            webView.reload()
            startLoadTimeout(in: webView)
        }

        func rememberDefaultUserAgent() {
            webView?.evaluateJavaScript("navigator.userAgent") { [weak self] value, _ in
                self?.defaultUserAgent = value as? String
            }
        }

        func applyUserAgent(_ mode: WebUserAgent, reload: Bool) {
            guard let webView else { return }
            let changed = appliedUserAgent != mode
            appliedUserAgent = mode
            switch mode {
            case .mobile:
                webView.customUserAgent = nil
            case .desktop:
                webView.customUserAgent = Coordinator.desktopUserAgent(from: defaultUserAgent)
            }
            if reload, changed {
                coverInitialPage(webView)
                // reload() would reuse the previous user agent’s request headers.
                if let current = webView.url {
                    webView.load(URLRequest(url: current))
                } else {
                    webView.reload()
                }
                startLoadTimeout(in: webView)
            }
        }

        static func desktopUserAgent(from mobile: String?) -> String {
            let engine = mobile.flatMap { firstMatch(of: "AppleWebKit/[\\d.]+", in: $0) } ?? "AppleWebKit/605.1.15"
            let version = mobile.flatMap { firstMatch(of: "Version/[\\d.]+", in: $0) } ?? "Version/17.0"
            return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) \(engine) (KHTML, like Gecko) \(version) Safari/605.1.15"
        }

        private static func firstMatch(of pattern: String, in value: String) -> String? {
            guard let expression = try? NSRegularExpression(pattern: pattern) else { return nil }
            let range = NSRange(value.startIndex..., in: value)
            guard let match = expression.firstMatch(in: value, range: range),
                  let matchRange = Range(match.range, in: value) else { return nil }
            return String(value[matchRange])
        }

        func webView(
            _ webView: WKWebView,
            didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            handler.respond(to: challenge, completionHandler: completionHandler)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url, let scheme = url.scheme?.lowercased() else {
                decisionHandler(.cancel)
                return
            }
            // Let WebKit carry the gateway’s client certificate through the download.
            if navigationAction.shouldPerformDownload {
                decisionHandler(.download)
                return
            }
            switch scheme {
            case "https":
                if handler.isGatewayHost(url.host ?? "") || webView === popup {
                    decisionHandler(.allow)
                } else {
                    UIApplication.shared.open(url)
                    decisionHandler(.cancel)
                }
            case "blob":
                if webView === popup { decisionHandler(.allow); return }
                decisionHandler(.cancel)
                downloads.fetchBlob(url, in: webView)
            case "data":
                if webView === popup { decisionHandler(.allow); return }
                decisionHandler(.cancel)
                downloads.saveDataURL(url)
            case "about":
                decisionHandler(url.absoluteString == "about:blank" ? .allow : .cancel)
            default:
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
        ) {
            if navigationResponse.isForMainFrame,
               let http = navigationResponse.response as? HTTPURLResponse {
                if http.statusCode >= 400 {
                    decisionHandler(.cancel)
                    if webView === self.webView {
                        cancelLoadTimeout()
                        handle.phase = .failed
                    }
                    return
                }
                if let disposition = http.value(forHTTPHeaderField: "Content-Disposition"),
                   disposition.lowercased().contains("attachment") {
                    if webView === self.webView { cancelLoadTimeout() }
                    decisionHandler(.download)
                    return
                }
            }
            decisionHandler(navigationResponse.canShowMIMEType ? .allow : .download)
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            guard webView === self.webView else { return }
            handle.phase = .loading
            handle.canGoBack = webView.canGoBack
            startLoadTimeout(in: webView)
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            guard webView === self.webView else { return }
            handle.canGoBack = webView.canGoBack
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard webView === self.webView else { return }
            cancelLoadTimeout()
            handle.canGoBack = webView.canGoBack
            handle.phase = .loaded
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if webView === popup { closePopup(); return }
            guard webView === self.webView else { return }
            if (error as NSError).code == NSURLErrorCancelled { return }
            cancelLoadTimeout()
            handle.phase = .failed
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            if webView === popup { closePopup(); return }
            guard webView === self.webView else { return }
            if (error as NSError).code == NSURLErrorCancelled { return }
            cancelLoadTimeout()
            handle.phase = .failed
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            if webView === popup { closePopup(); return }
            guard webView === self.webView else { return }
            cancelLoadTimeout()
            closePopup()
            onProcessTerminated()
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            guard popup == nil, let parent = self.webView else { return nil }
            let child = WKWebView(frame:parent.bounds,configuration:configuration)
            child.autoresizingMask = [.flexibleWidth,.flexibleHeight]
            child.navigationDelegate = self
            child.uiDelegate = self
            child.customUserAgent = parent.customUserAgent
            child.overrideUserInterfaceStyle = parent.overrideUserInterfaceStyle
            child.isOpaque = true
            child.backgroundColor = .white
            child.scrollView.backgroundColor = .white
            parent.addSubview(child)
            popup = child
            popupLoading = Self.loadingSurface(in: child)
            let close = UIButton(type:.close)
            close.translatesAutoresizingMaskIntoConstraints = false
            close.addAction(UIAction { [weak self] _ in self?.closePopup() },for:.touchUpInside)
            parent.addSubview(close)
            NSLayoutConstraint.activate([close.topAnchor.constraint(equalTo:parent.safeAreaLayoutGuide.topAnchor,constant:8),close.trailingAnchor.constraint(equalTo:parent.safeAreaLayoutGuide.trailingAnchor,constant:-12)])
            popupClose = close
            return child
        }

        func webViewDidClose(_ webView: WKWebView) { if webView === popup { closePopup() } }

        func webView(
            _ webView: WKWebView,
            requestMediaCapturePermissionFor origin: WKSecurityOrigin,
            initiatedByFrame frame: WKFrameInfo,
            type: WKMediaCaptureType,
            decisionHandler: @escaping (WKPermissionDecision) -> Void
        ) {
            guard origin.protocol == "https", handler.isGatewayHost(origin.host),
                  webView === self.webView || webView === popup else {
                decisionHandler(.deny)
                return
            }
            let page = webView.url
            WebPermissions.requestMedia(type) { [weak self, weak webView] granted in
                guard granted, let self, let webView, webView.url == page,
                      webView === self.webView || webView === self.popup else {
                    decisionHandler(.deny)
                    return
                }
                decisionHandler(.grant)
            }
        }

        private func startLoadTimeout(in webView: WKWebView) {
            cancelLoadTimeout()
            loadTimeout = Timer.scheduledTimer(withTimeInterval: 20, repeats: false) { [weak self, weak webView] _ in
                guard let self, let webView, webView === self.webView else { return }
                self.loadTimeout = nil
                self.handle.phase = .failed
                webView.stopLoading()
            }
        }

        private func cancelLoadTimeout() {
            loadTimeout?.invalidate()
            loadTimeout = nil
        }

        func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
            download.delegate = downloads
        }

        func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
            download.delegate = downloads
        }
    }
}

// WKUserContentController retains its handlers. Each relay captures its owner weakly.
final class ScriptMessageRelay: NSObject, WKScriptMessageHandler {

    private let onMessage: (WKScriptMessage) -> Void

    init(onMessage: @escaping (WKScriptMessage) -> Void) {
        self.onMessage = onMessage
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        onMessage(message)
    }
}

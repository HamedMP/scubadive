import WebKit

/// Own the page independently of the visible popover. Only the local Rust
/// service supplies code. Its outbound signaling socket is a subresource.
@MainActor final class Relay: NSObject, WKNavigationDelegate {
    private let web: WKWebView
    let live: PhoneLive
    private let url: URL
    private let failed: () -> Void

    init?(_ address: String, failed: @escaping () -> Void) {
        guard address.range(of: #"^http://127\.0\.0\.1:[0-9]{1,5}/relay#(?:resume\.)?[0-9a-f]{64}$"#,
                            options: .regularExpression) != nil,
              let url = URL(string: address), let port = url.port, (1...65535).contains(port)
        else { return nil }

        self.url = url
        self.failed = failed
        let config = WKWebViewConfiguration()
        live = PhoneLive(port: port)
        config.userContentController.addScriptMessageHandler(live, contentWorld: .page, name: "phoneLive")
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.preferences.inactiveSchedulingPolicy = .none
        web = WKWebView(frame: CGRect(x: 0, y: 0, width: 64, height: 64), configuration: config)
        super.init()
        web.navigationDelegate = self
        web.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10))
    }

    func setSharing(_ enabled: Bool) {
        // Only publish the host's acknowledged state. This cannot grant capture.
        web.evaluateJavaScript(enabled ? "window.scubadiveScreen(true)" : "window.scubadiveScreen(false)",
                               completionHandler: nil)
    }

    func close(unpair: Bool) {
        live.disconnect()
        web.navigationDelegate = nil
        guard unpair else {
            web.stopLoading()
            web.loadHTMLString("", baseURL: nil)
            return
        }
        // The helper stops locally even when the phone is unreachable.
        // Give the active data channel a chance to deliver revocation.
        web.evaluateJavaScript("window.scubadiveUnpair?.()") { [web] _, _ in
            web.stopLoading()
            web.loadHTMLString("", baseURL: nil)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let local = action.targetFrame?.isMainFrame == true && action.request.url == url
        if !local && Session.shared.dryRun { print("Self-test blocked navigation") }
        decisionHandler(local ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // WebKit can finish navigation while deferred modules are still loading.
        // Wait for the relay itself to confirm setup before judging readiness.
        let check = """
          if (location.pathname !== '/relay' || !window.crypto?.subtle ||
              typeof RTCPeerConnection !== 'function') return false;
          if (!window.scubadiveReady) {
            await new Promise(resolve => {
              const timer = setTimeout(resolve, 8000);
              addEventListener('scubadive-ready', () => {
                clearTimeout(timer);
                resolve();
              }, {once: true});
            });
          }
          return !location.hash && window.scubadiveReady === true;
          """
        webView.callAsyncJavaScript(check, arguments: [:], in: nil, in: .page) { [weak self] result in
            guard let self else { return }
            if case .success(let value) = result, value as? Bool == true {
                if Session.shared.dryRun { print("Self-test: local relay ready.") }
            } else {
                self.failed()
            }
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        if Session.shared.dryRun { print("Relay load failed", (error as NSError).code) }
        failed()
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!,
                 withError error: Error) {
        if Session.shared.dryRun { print("Relay load failed", (error as NSError).code) }
        failed()
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { failed() }
}

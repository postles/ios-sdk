import UIKit
import WebKit

public enum InAppAction: String, CaseIterable {
    case dismiss, custom
}

protocol InAppModelViewControllerDelegate: AnyObject {
    var useDarkMode: Bool { get }
    func didDisplay(notification: PostlesNotification)
    func handle(action: InAppAction, context: [String: Any], notification: PostlesNotification)
    func onError(error: Error, source: Postles.ErrorSource)
}

class InAppModalViewController: UIViewController {

    weak var delegate: InAppModelViewControllerDelegate?

    private let webView = WKWebView()
    private let contentController = WKUserContentController()
    private var notification: PostlesNotification!

    private var initialLoadNavigation: WKNavigation?

    init?(
        notification: PostlesNotification,
        delegate: InAppModelViewControllerDelegate,
    ) {
        guard let content = notification.content as? HtmlNotification else { return nil }
        self.notification = notification
        self.delegate = delegate

        super.init(nibName: nil, bundle: nil)

        modalPresentationStyle = .overFullScreen

        view.backgroundColor = .clear

        view.addSubview(webView)
        webView.isOpaque = false
        webView.backgroundColor = UIColor.clear
        webView.scrollView.backgroundColor = UIColor.clear
        webView.configuration.preferences.javaScriptEnabled = true
        webView.navigationDelegate = self

        #if DEBUG
        if #available(iOS 16.4, *) {
            webView.isInspectable = true
        }
        #endif
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.pinToEdges(parentView: view)

        InAppAction.allCases.forEach {
            webView.configuration.userContentController.add(self, name: $0.rawValue)
        }

        let closeScript = "window.dismiss = function() { window.webkit.messageHandlers.dismiss.postMessage(''); }"
        let closeUserScript = WKUserScript(source: closeScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        webView.configuration.userContentController.addUserScript(closeUserScript)

        let customSource = "window.trigger = function(obj) { window.webkit.messageHandlers.custom.postMessage(obj); }"
        let customUserScript = WKUserScript(source: customSource, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        webView.configuration.userContentController.addUserScript(customUserScript)

        initialLoadNavigation = webView.loadHTMLString(content.html, baseURL: nil)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        delegate?.didDisplay(notification: notification)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func processAction(action: InAppAction, body: [String: Any] = [:]) {
        delegate?.handle(action: action, context: body, notification: notification)
    }
}

extension InAppModalViewController: WKNavigationDelegate, WKScriptMessageHandler {
    private static var addDarkMode: String = "document.documentElement.classList.add('darkMode');"
    private static var removeDarkMode: String = "document.documentElement.classList.remove('darkMode');"

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        delegate?.onError(error: error, source: .popupWebView)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let navigation, navigation === initialLoadNavigation else { return }
        if delegate?.useDarkMode == true {
            webView.evaluateJavaScript(Self.addDarkMode)
        } else {
            webView.evaluateJavaScript(Self.removeDarkMode)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let navigation = InAppNavigation(
            url: navigationAction.request.url,
            type: navigationAction.navigationType,
            isMainFrame: navigationAction.targetFrame?.isMainFrame == true
        )
        switch navigation {
        case .allow:
            decisionHandler(.allow)
        case .ignore:
            decisionHandler(.cancel)
        case .action(let action, let body):
            decisionHandler(.cancel)
            processAction(action: action, body: body)
        case .open(let url):
            decisionHandler(.cancel)
            if UIApplication.shared.canOpenURL(url) {
                UIApplication.shared.open(url)
            }
        }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let action = InAppAction(rawValue: message.name) else { return }
        processAction(action: action, body: message.body as? [String: Any] ?? [:])
    }
}

enum InAppNavigation {
    case allow
    case ignore
    case action(InAppAction, [String: Any])
    case open(URL)

    init(url: URL?, type: WKNavigationType, isMainFrame: Bool) {
        guard let url, url.absoluteString != "about:blank" else {
            self = .allow
            return
        }
        guard type == .linkActivated, isMainFrame else {
            self = .ignore
            return
        }
        // `parcelvoy://` is the pre-rename scheme; existing templates still use it
        if let scheme = url.scheme?.lowercased(), scheme == "postles" || scheme == "parcelvoy" {
            self = url.host?.lowercased() == "dismiss" ? .action(.dismiss, [:]) : .action(.custom, ["url": url.absoluteString])
        } else {
            self = .open(url)
        }
    }
}

import AppKit
import WebKit

/// The Artifacts window's page: the artifact's claude.ai page, on the data store the Viewer's pages use so the claude.ai sign-in carries over.
final class ArtifactPage: NSViewController, WKUIDelegate {
  let webView: WKWebView
  private(set) var shownId: String?
  private let placeholder = ViewerPlaceholder()

  init() {
    let configuration = WKWebViewConfiguration()

    configuration.applicationNameForUserAgent = LivePage.safariName
    configuration.userContentController.addUserScript(WKUserScript(source: "let style = document.createElement('style'); style.textContent = 'body > header { display: none !important; } body > main { position: absolute !important; top: 0 !important; }'; document.documentElement.appendChild(style);", injectionTime: .atDocumentStart, forMainFrameOnly: true))
    webView = WKWebView(frame: .zero, configuration: configuration)
    super.init(nibName: nil, bundle: nil)
    webView.uiDelegate = self
    webView.allowsBackForwardNavigationGestures = true
    webView.isInspectable = true
    webView.setAccessibilityLabel(String(localized: .viewerPage))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ArtifactPage is built in code") }

  override func loadView() {
    let root = NSView()

    placeholder.show(symbol: "rectangle.stack", title: String(localized: .artifactsNoSelection))

    for view in [webView, placeholder] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      root.addSubview(view)
      NSLayoutConstraint.activate([
        view.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
        view.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        view.leadingAnchor.constraint(equalTo: root.leadingAnchor),
        view.trailingAnchor.constraint(equalTo: root.trailingAnchor)
      ])
    }

    webView.isHidden = true
    view = root
  }

  func show(_ row: ArtifactRow) {
    guard row.id != shownId else { return }

    shownId = row.id
    placeholder.isHidden = true
    webView.isHidden = false
    webView.load(URLRequest(url: row.openURL))
  }

  /// A link that asks for a new window opens in the default browser.
  func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
    if let url = navigationAction.request.url { NSWorkspace.shared.open(url) }

    return nil
  }
}

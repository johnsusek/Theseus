import AppKit
import TheseusCore
import TheseusUI
import WebKit

/// The Artifacts window's page: the picked artifact, or why it could not be opened.
final class ArtifactPage: NSViewController, WKUIDelegate {
  let webView: WKWebView
  private(set) var shown: LocalArtifact?
  private let placeholder = ViewerPlaceholder()

  init() {
    let configuration = WKWebViewConfiguration()

    configuration.applicationNameForUserAgent = LivePage.safariName
    configuration.setURLSchemeHandler(ArtifactSchemeHandler.shared, forURLScheme: LocalArtifact.scheme)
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

  func show(_ artifact: LocalArtifact) {
    guard artifact != shown else { return }

    shown = artifact
    placeholder.isHidden = true
    webView.isHidden = false
    webView.load(URLRequest(url: artifact.url))
  }

  func show(failure: Error, for artifact: LocalArtifact) {
    shown = nil
    webView.isHidden = true
    placeholder.isHidden = false
    placeholder.show(symbol: "exclamationmark.triangle", title: String(localized: .artifactsOpenFailed(name: artifact.manifest.name)), detail: failure.localizedDescription)
  }

  /// A link that asks for a new window opens in the default browser.
  func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
    if let url = navigationAction.request.url { NSWorkspace.shared.open(url) }

    return nil
  }
}

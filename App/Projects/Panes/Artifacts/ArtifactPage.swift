import AppKit
import TheseusCore
import TheseusUI
import WebKit

/// Tells its owner when it may have come on screen or left it: it moved to a window, it or a view above it was hidden or shown, or the
/// window was ordered in or out.
private final class PresenceView: NSView {
  var onChange: () -> Void = {}

  var isPresent: Bool { window?.isVisible == true && !isHiddenOrHasHiddenAncestor }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)

    if let window { NotificationCenter.default.addObserver(self, selector: #selector(windowChanged(_:)), name: NSWindow.didChangeOcclusionStateNotification, object: window) }

    onChange()
  }

  override func viewDidHide() {
    super.viewDidHide()
    onChange()
  }

  override func viewDidUnhide() {
    super.viewDidUnhide()
    onChange()
  }

  @objc private func windowChanged(_ notification: Notification) { onChange() }
}

/// Under the Artifacts table: the selected web artifact's page, served by the Viewer's `artifact://` handler, so the same approval and
/// folder checks decide what loads. A native artifact runs only in a project window, which Open brings forward. A page loads only while
/// the pane is on screen, so a hidden pane or a closed window runs no artifact's scripts.
final class ArtifactPage: NSViewController, WKNavigationDelegate {
  unowned let app: AppDelegate
  private let note = NSTextField(labelWithString: String(localized: .projectsArtifactsNone))
  private let open = NSButton(title: String(localized: .projectsArtifactsOpen), target: nil, action: nil)
  private let placeholder = NSStackView()
  private var webView: WKWebView?
  /// The address the web view was given, nil while it has none.
  private var loaded: URL?
  private var wasPresent = false
  private(set) var shown: ListedArtifact?
  var onOpen: (ListedArtifact) -> Void = { _ in }
  /// The page came on screen.
  var onAppear: () -> Void = {}

  init(app: AppDelegate) {
    self.app = app
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ArtifactPage is built in code") }

  var isPresent: Bool { (viewIfLoaded as? PresenceView)?.isPresent == true }

  override func loadView() {
    let root = PresenceView()

    note.font = .preferredFont(forTextStyle: .title3)
    note.textColor = .secondaryLabelColor
    note.alignment = .center
    open.target = self
    open.action = #selector(openShown(_:))
    placeholder.setViews([note, open], in: .center)
    placeholder.orientation = .vertical
    placeholder.spacing = 12
    placeholder.translatesAutoresizingMaskIntoConstraints = false
    root.addSubview(placeholder)
    NSLayoutConstraint.activate([
      placeholder.centerYAnchor.constraint(equalTo: root.centerYAnchor),
      placeholder.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor, constant: 16),
      placeholder.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -16),
      placeholder.centerXAnchor.constraint(equalTo: root.centerXAnchor)
    ])
    root.onChange = { [unowned self] in refresh() }
    view = root
    refresh()
  }

  func show(_ listed: ListedArtifact?) {
    guard listed != shown else { return }

    shown = listed
    refresh()
  }

  @objc private func openShown(_ sender: Any?) {
    guard let shown else { return }

    onOpen(shown)
  }

  /// Shows the web artifact's page while the pane is on screen and lets it go otherwise; a native artifact or none shows a note.
  private func refresh() {
    guard isViewLoaded else { return }

    let present = isPresent

    if present, !wasPresent { onAppear() }

    wasPresent = present
    note.stringValue = shown == nil ? String(localized: .projectsArtifactsNone) : String(localized: .projectsArtifactsAppNote)
    open.isHidden = shown == nil

    guard present, let page = shown, !page.artifact.isNative else { return close() }

    load(page)
  }

  private func load(_ page: ListedArtifact) {
    let url = page.artifact.url
    guard loaded != url else { return }

    // The handler serves only registered folders.
    do {
      try app.localArtifacts.register(page.folder)
    } catch {
      log.error("Artifact \(page.folder.path, privacy: .public) not registered: \(error.localizedDescription, privacy: .public)")
      close()
      note.stringValue = error.localizedDescription
      return
    }

    let webView = webView ?? makeWebView()
    placeholder.isHidden = true
    loaded = url
    webView.load(URLRequest(url: url))
  }

  private func makeWebView() -> WKWebView {
    let configuration = WKWebViewConfiguration()
    configuration.setURLSchemeHandler(app.artifactScheme, forURLScheme: LocalArtifact.scheme)

    let webView = WKWebView(frame: .zero, configuration: configuration)
    webView.navigationDelegate = self
    webView.isInspectable = true
    webView.setAccessibilityLabel(String(localized: .viewerPage))
    webView.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(webView)
    NSLayoutConstraint.activate([
      webView.topAnchor.constraint(equalTo: view.topAnchor),
      webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      webView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
    ])
    self.webView = webView
    return webView
  }

  /// Ends the page and its process, so none of its scripts run while nobody sees it.
  private func close() {
    webView?.removeFromSuperview()
    webView = nil
    loaded = nil
    placeholder.isHidden = false
  }

  /// The page stays on its own artifact. Command-click opens a web link in the user's browser, as in the Viewer, and only web addresses
  /// leave, so a script cannot open an app or a custom scheme.
  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
    guard let url = action.request.url else { return .cancel }

    if action.navigationType == .linkActivated, action.modifierFlags.contains(.command), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
      NSWorkspace.shared.open(url)
      return .cancel
    }

    guard action.targetFrame?.isMainFrame == true else { return .allow }

    return url.scheme == LocalArtifact.scheme && url.host() == loaded?.host() ? .allow : .cancel
  }
}

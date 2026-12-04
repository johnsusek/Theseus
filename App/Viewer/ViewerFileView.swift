import AppKit
import Quartz
import WebKit

/// The file a Viewer shows. Markdown is drawn the way GitHub draws it; anything else goes through Quick Look. It follows the file as
/// it changes on disk, and says so when the file is gone.
final class ViewerFileView: NSView, WKNavigationDelegate {
  private static let markdownExtensions: Set = ["md", "markdown", "mdown", "mkd"]

  private(set) var url: URL?
  /// The file changed on disk.
  var onChange: (URL) -> Void = { _ in }
  /// A link to show in the Viewer.
  var onLink: (ViewerTarget) -> Void = { _ in }
  /// The file's context menu, above WebKit's for Markdown.
  var menuItems: () -> [NSMenuItem] = { [] }
  private let pages = MarkdownSchemeHandler()
  private lazy var webView = markdownView()
  private lazy var quickLook = QLPreviewView(frame: .zero, style: .normal)!
  private let missing = ViewerPlaceholder()
  private var watch: DispatchSourceFileSystemObject?
  private var reloading: Task<Void, Never>?
  private var isMissing = false

  /// How much of the bottom edge the grid's bar covers. Markdown scrolls under it; Quick Look and the missing-file note stop above it.
  var bottomInset = 0.0 {
    didSet {
      if bottomInset != oldValue { needsLayout = true }
    }
  }

  static func isMarkdown(_ url: URL) -> Bool { markdownExtensions.contains(url.pathExtension.lowercased()) }

  var isMarkdown: Bool { url.map(Self.isMarkdown) ?? false }
  /// What takes the keyboard to scroll the file.
  var focusView: NSView { isMissing ? self : isMarkdown ? webView : quickLook }

  /// The page's own scripts are off; GitHub's additions run in the app's script world.
  private func markdownView() -> ViewerWebView {
    let configuration = WKWebViewConfiguration()

    configuration.setURLSchemeHandler(pages, forURLScheme: MarkdownPage.scheme)
    configuration.defaultWebpagePreferences.allowsContentJavaScript = false
    MarkdownPage.scripts.forEach(configuration.userContentController.addUserScript)

    let webView = ViewerWebView(frame: .zero, configuration: configuration)
    webView.navigationDelegate = self
    webView.menuItems = { [unowned self] in menuItems() }
    webView.setAccessibilityLabel(String(localized: .viewerFile))
    return webView
  }

  /// Shows `url`, and follows it on disk. A file already showing stays as it is.
  func show(_ url: URL) {
    guard url != self.url || isMissing != !FileManager.default.fileExists(atPath: url.path) else { return }

    self.url = url
    load()
    watchFile()
  }

  private func load() {
    guard let url else { return }

    isMissing = !FileManager.default.fileExists(atPath: url.path)

    if isMissing {
      log.error("The Viewer's file \(url.path, privacy: .public) is gone")
      missing.show(symbol: "doc.questionmark", title: String(localized: .viewerFileMissing), detail: url.path)
    }

    let content = isMissing ? missing : isMarkdown ? webView : quickLook

    if content.superview !== self {
      subviews.forEach { $0.removeFromSuperview() }
      addSubview(content)
      needsLayout = true
    }

    guard !isMissing else { return }

    if isMarkdown {
      pages.document = url
      webView.load(URLRequest(url: MarkdownPage.address(of: url)))
    } else {
      quickLook.previewItem = url as NSURL
    }
  }

  /// Quick Look draws to its edges, so it gets a margin; Markdown has its own. The view may still be zero-sized when a file first shows,
  /// where `insetBy` would give a null rect, so the margin is clamped.
  override func layout() {
    super.layout()

    for view in subviews {
      if view === webView {
        webView.frame = bounds
        webView.obscuredContentInsets.bottom = bottomInset
        continue
      }

      let margin = view is QLPreviewView ? 16.0 : 0

      view.frame = NSRect(x: margin, y: bottomInset + margin, width: max(bounds.width - margin * 2, 0), height: max(bounds.height - bottomInset - margin * 2, 0))
    }
  }

  func stop() {
    watch?.cancel()
    watch = nil
    reloading?.cancel()
  }

  /// Watches the file's descriptor. A save that replaces the file, as many editors do, ends the watch, so every event starts a new one.
  private func watchFile() {
    watch?.cancel()
    watch = nil
    guard let url else { return }

    let descriptor = open(url.path, O_EVTONLY)
    guard descriptor >= 0 else { return }

    let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .extend, .delete, .rename], queue: .main)
    source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.fileChanged() } }
    source.setCancelHandler { Darwin.close(descriptor) }
    source.resume()
    watch = source
  }

  /// Waits for a burst of writes to settle before reading the file again. Markdown swaps the article in place, so the scroll position stays.
  private func fileChanged() {
    reloading?.cancel()
    reloading = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(150))
      guard let self, !Task.isCancelled, let url else { return }

      if isMissing || !FileManager.default.fileExists(atPath: url.path) {
        load()
      } else if !isMarkdown {
        quickLook.refreshPreviewItem()
      } else if webView.isLoading {
        webView.reload()
      } else {
        let body = (try? String(contentsOf: url, encoding: .utf8)).map(MarkdownPage.body) ?? String(localized: .viewerFileUnreadable(path: url.path))
        _ = try? await webView.callAsyncJavaScript("update(html)", arguments: ["html": body], contentWorld: .defaultClient)
      }

      onChange(url)
      watchFile()
    }
  }

  /// In-page anchors scroll. A web link shows in the Viewer, and so does a path link, resolved against the shown file's folder; a folder
  /// opens in Finder. Command-click opens the link in its default app instead.
  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
    guard let link = action.request.url else { return .cancel }
    guard action.navigationType == .linkActivated else { return link.scheme == MarkdownPage.scheme ? .allow : .cancel }

    let isCommand = action.modifierFlags.contains(.command)
    let string = link.scheme == MarkdownPage.scheme ? link.path(percentEncoded: false) : link.absoluteString

    guard let url, let target = FilePaths.target(ofLink: string, in: url.deletingLastPathComponent()) else {
      if isCommand || !["http", "https"].contains(link.scheme?.lowercased()) {
        NSWorkspace.shared.open(link)
      } else {
        onLink(.page(link.absoluteString))
      }

      return .cancel
    }

    if target == url.standardizedFileURL { return .allow }

    var isFolder: ObjCBool = false

    if !FileManager.default.fileExists(atPath: target.path, isDirectory: &isFolder) {
      NSSound.beep()
    } else if isFolder.boolValue || isCommand {
      NSWorkspace.shared.open(target)
    } else {
      onLink(.file(target))
    }

    return .cancel
  }

  /// Finds the next or previous match in a Markdown file.
  func find(_ text: String, backwards: Bool) {
    guard isMarkdown, !isMissing, !text.isEmpty else { return }

    let configuration = WKFindConfiguration()
    configuration.backwards = backwards

    webView.find(text, configuration: configuration) { result in
      if !result.matchFound { NSSound.beep() }
    }
  }
}

import AppKit
import TheseusCore
import WebKit

/// A widget the model drew with `show_widget`: its HTML or SVG in a page that gives it the desktop app's widget host,
/// at most 680 points wide, as tall as its content. The page's `sendPrompt(text)` sends the text as the user's reply
/// and its http, https and mailto links go to `onLink`, both only within a second of a click or key press the view saw.
final class WidgetView: NSView, CardContent, WKNavigationDelegate {
  static let widest = 680.0
  /// Each widget's height as its page last measured it, so a widget drawn again starts at its size. The cache drops the oldest past its limit.
  private static let heights = {
    let cache = NSCache<NSString, NSNumber>()
    cache.countLimit = 500
    return cache
  }()
  private static let stylesheet: String? = {
    guard let url = Bundle.module.url(forResource: "widget-host", withExtension: "css") else { return nil }

    do {
      return try String(contentsOf: url, encoding: .utf8)
    } catch {
      log.error("Could not read widget-host.css: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }()
  private let widget: Widget
  private let webView: WidgetWebView
  private let onResize: () -> Void
  /// Shrinks the page reported in a row, and the tallest height it reported.
  private var shrinks = 0
  private var tallest = 0.0

  override var isFlipped: Bool { true }

  init(_ widget: Widget, onReply: @escaping (String) -> Void, onLink: @escaping (URL) -> Void, onResize: @escaping () -> Void) {
    self.widget = widget
    self.onResize = onResize
    let configuration = WKWebViewConfiguration()
    let messages = WidgetMessages()
    configuration.userContentController.add(messages, name: "widget")
    configuration.userContentController.addUserScript(WKUserScript(source: Self.hostScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    configuration.userContentController.addUserScript(WKUserScript(source: Self.sizeScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    webView = WidgetWebView(frame: .zero, configuration: configuration)
    super.init(frame: .zero)

    messages.onMessage = { [weak self] body in
      guard let self, let kind = body["kind"] as? String else { return }

      if kind == "height" {
        (body["height"] as? Double).map { resized(to: CGFloat($0)) }
        return
      }

      // The page's script is the model's code, so a prompt or link needs input the view itself saw.
      guard webView.lastInput.timeIntervalSinceNow > -1 else { return log.error("widget \(kind, privacy: .public) without a click was ignored") }

      if kind == "prompt" { (body["text"] as? String).map(onReply) }

      guard kind == "link", let url = (body["url"] as? String).flatMap(URL.init(string:)) else { return }
      guard ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") else { return log.error("widget link with scheme \(url.scheme ?? "none", privacy: .public) was ignored") }

      onLink(url)
    }

    webView.navigationDelegate = self
    webView.setAccessibilityLabel(widget.title)
    addSubview(webView)

    if Self.stylesheet == nil { log.error("widget-host.css is missing; widgets show without the host's styles") }

    webView.loadHTMLString(page, baseURL: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("WidgetView is built in code") }

  /// The guide `show_widget` follows allows scripts, styles and fonts from these hosts only.
  private static let allowed = "https://cdnjs.cloudflare.com https://esm.sh https://cdn.jsdelivr.net https://unpkg.com"

  private var mode: String { effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? "dark" : "light" }

  /// The transcript's background in this appearance, which the page draws behind the widget.
  private var background: String {
    var hex = ""

    effectiveAppearance.performAsCurrentDrawingAppearance {
      guard let color = NSColor.windowBackgroundColor.usingColorSpace(.sRGB) else { return log.error("Window background has no sRGB form; the widget page keeps its own background") }

      hex = String(format: "#%02x%02x%02x", Int((color.redComponent * 255).rounded()), Int((color.greenComponent * 255).rounded()), Int((color.blueComponent * 255).rounded()))
    }

    return hex
  }

  private var page: String {
    let policy = "default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval' \(Self.allowed); style-src 'unsafe-inline' \(Self.allowed) https://fonts.googleapis.com; font-src data: \(Self.allowed) https://fonts.gstatic.com; img-src data: blob: \(Self.allowed); connect-src \(Self.allowed)"

    return """
    <!doctype html><html data-mode="\(mode)" style="--page: \(background)"><head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="\(policy)">
    <link rel="stylesheet" href="https://cdn.jsdelivr.net/npm/@tabler/icons-webfont@3.55.0/dist/tabler-icons.min.css">
    <style>\(Self.stylesheet ?? "")</style></head><body>\(widget.code)</body></html>
    """
  }

  /// The host's functions, and links that leave the page.
  private static let hostScript = """
  window.sendPrompt = (text) => {
    if (navigator.userActivation && !navigator.userActivation.isActive) return;
    webkit.messageHandlers.widget.postMessage({kind: "prompt", text: String(text)});
  };
  window.openLink = (url) => webkit.messageHandlers.widget.postMessage({kind: "link", url: String(new URL(url, location.href))});
  document.addEventListener("click", (event) => {
    let link = event.target.closest && event.target.closest("a[href]");
    // An anchor within the page jumps there as usual.
    if (!link || link.getAttribute("href").startsWith("#")) return;
    event.preventDefault();
    openLink(link.href);
  }, true);
  """

  /// Reports the content's height whenever it changes, in a scope of its own so the widget's globals cannot replace it.
  private static let sizeScript = """
  (() => {
    let reportHeight = () => webkit.messageHandlers.widget.postMessage({kind: "height", height: Math.ceil(document.body.getBoundingClientRect().height)});
    new ResizeObserver(reportHeight).observe(document.body);
    reportHeight();
  })();
  """

  /// The height to draw at before the page has measured itself: an SVG's from its view box, or a guess.
  private func estimatedHeight(width: CGFloat) -> CGFloat {
    guard let box = widget.code.firstMatch(of: /viewBox="0 0 ([\d.]+) ([\d.]+)"/), let boxWidth = Double(box.1), let boxHeight = Double(box.2), boxWidth > 0 else { return 200 }

    return ceil(boxHeight * width / boxWidth)
  }

  private var measured: CGFloat? { Self.heights.object(forKey: widget.id as NSString).map { CGFloat($0.doubleValue) } }

  func height(for width: CGFloat) -> CGFloat { measured ?? estimatedHeight(width: min(width, Self.widest)) }

  private func resized(to height: CGFloat) {
    guard height > 0, measured != height else { return }

    // Content sized by the viewport, such as 80vh, shrinks with every resize, so after three shrinks in a row the widget keeps its tallest height.
    shrinks = height < (measured ?? 0) ? shrinks + 1 : 0
    tallest = max(tallest, height)
    let shown = shrinks >= 3 ? tallest : height
    guard measured != shown else { return }

    Self.heights.setObject(NSNumber(value: Double(shown)), forKey: widget.id as NSString)
    onResize()
  }

  override func layout() {
    super.layout()
    webView.frame = NSRect(x: 0, y: 0, width: min(bounds.width, Self.widest), height: bounds.height)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    webView.evaluateJavaScript("document.documentElement.dataset.mode = '\(mode)'; document.documentElement.style.setProperty('--page', '\(background)')")
  }

  /// Only the page itself loads in the view; a link goes to `onLink` through the page's script.
  func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
    navigationAction.targetFrame?.isMainFrame == false || navigationAction.request.url?.scheme == "about" ? .allow : .cancel
  }
}

/// The scroll wheel moves the transcript: a widget sizes itself to its content, so it has nothing of its own to scroll.
/// It also notes when the user last clicked or typed in it, which gates the page's prompts and links.
private final class WidgetWebView: WKWebView {
  var lastInput = Date.distantPast

  override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }

  override func mouseDown(with event: NSEvent) {
    lastInput = Date()
    super.mouseDown(with: event)
  }

  override func keyDown(with event: NSEvent) {
    lastInput = Date()
    super.keyDown(with: event)
  }
}

/// Takes the page's messages without the content controller keeping the view alive.
private final class WidgetMessages: NSObject, WKScriptMessageHandler {
  var onMessage: ([String: Any]) -> Void = { _ in }

  func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
    (message.body as? [String: Any]).map(onMessage)
  }
}

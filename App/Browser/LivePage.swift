import AppKit
import TheseusCore
import WebKit

/// A page of a conversation's Viewer that is loaded now: its web view, how its loads end, and the dialogs the page raises. Claude's
/// browser tools call it a tab.
@MainActor
final class LivePage: NSObject, ViewerTabPage, WKNavigationDelegate, WKUIDelegate {
  /// The content world the page scripts answer in, apart from the page's own scripts.
  static let world = WKContentWorld.world(name: "Theseus")
  static let requestWithReader = "\"use strict\";\nif (!globalThis.safaripilot) {\n\(script("page-content"))\n}\nreturn await safaripilot(request)"
  private static let captureScript = script("page-main")

  let id: String
  let webView: ViewerWebView
  private unowned let viewer: Viewer
  /// The Viewer item the page shows under: its site's once a load has finished there, and its own while it is blank.
  var itemId: String
  /// A count that orders the live pages by when each was last shown or driven.
  var lastUsed = 0
  /// The user asked for the address being loaded, so the page it lands on is kept.
  var opensForUser = false
  /// The user opened the page, or a page they opened opened it, so it lists with their items and not Claude's.
  var isUsers = false
  private var observations: [NSKeyValueObservation] = []
  /// Why the last load failed, until the next one starts.
  private var loadFailure: String?
  /// The load of the page that says so, which is not a new load to wait for.
  private var failurePage: WKNavigation?
  /// When the page's process last quit, so a page that crashes on every load stops reloading.
  private var crashes: [Date] = []
  /// The page size `resize_window` emulates, in page px, which the Viewer scales down to fit. Nil fills the Viewer.
  var viewport: NSSize? {
    didSet { webView.superview?.needsLayout = true }
  }
  /// Tool calls driving the page now. A dialog the page raises meanwhile is dismissed and reported, since nobody may be there to answer it.
  var driving = 0
  /// The first few dialogs dismissed since the last tool call took them, and how many came after, so a page raising them in a loop
  /// can't grow the list without bound.
  private var dismissedDialogs: [String] = []
  private var moreDismissedDialogs = 0
  /// Dialogs on screen, which block the page's script until the user answers them.
  private(set) var openDialogs = 0
  private var waiters: [LoadWaiter] = []
  private var nextWaiter = 0

  private enum LoadEvent { case start, end }

  private struct LoadWaiter {
    let id: Int
    let event: LoadEvent
    let continuation: CheckedContinuation<Bool, Never>
  }

  var url: URL? { webView.url }
  var title: String { webView.title.flatMap { $0.isEmpty ? nil : $0 } ?? webView.url?.host() ?? String(localized: .viewerUntitled) }
  /// A page with nothing loaded yet reports no address or about:blank.
  var isBlank: Bool { url == nil || url?.absoluteString == "about:blank" }
  /// The item of a page with nothing loaded, which is the page's own.
  var blankItemId: String { Self.blankItemId(id) }
  /// The page says why its load failed, in place of what it was asked for.
  var showsFailure: Bool { loadFailure != nil }
  /// The last load failed because nothing answers at its address, as when a local server has stopped.
  private(set) var cannotConnect = false

  var pageView: NSView { webView }
  var focusView: NSView { webView }
  var findClient: (any NSTextFinderClient)? { webView }
  var layout: ViewerPageLayout { .underToolbar(webView, viewport: viewport) }
  var canGoBack: Bool { webView.canGoBack }
  var canGoForward: Bool { webView.canGoForward }
  var isLoading: Bool { webView.isLoading }
  var hasPicture: Bool { !isBlank && !showsFailure }

  /// The address, which cannot be picked, then the page's navigation.
  var menuItems: [NSMenuItem] {
    var entries: [NSMenuItem] = []

    if !isBlank, let address = url?.absoluteString {
      let shown = NSMenuItem(title: address, action: nil, keyEquivalent: "")

      shown.isEnabled = false
      entries += [shown, .separator()]
    }

    for (title, action) in [(LocalizedStringResource.menuViewerBack, #selector(Viewer.viewerBack(_:))), (.menuViewerForward, #selector(Viewer.viewerForward(_:))), (.menuViewerReloadPage, #selector(Viewer.reloadViewerPage(_:)))] {
      let entry = NSMenuItem(title: String(localized: title), action: action, keyEquivalent: "")

      entry.target = viewer
      entries.append(entry)
    }

    return entries
  }

  func goBack() { webView.goBack() }

  func goForward() { webView.goForward() }

  func reload() { webView.reload() }

  func stopLoading() { webView.stopLoading() }

  /// The Viewer takes the web view out of its view; the page holds nothing else.
  func stop() {}

  /// `configuration` is the one WebKit hands over for a window the page opens; nil makes the Viewer's own.
  init(id: String, viewer: Viewer, itemId: String?, configuration: WKWebViewConfiguration? = nil) {
    self.id = id
    self.viewer = viewer
    self.itemId = itemId ?? Self.blankItemId(id)
    webView = ViewerWebView(frame: .zero, configuration: configuration ?? Self.configuration(artifacts: viewer.conversation.app.artifactScheme))
    super.init()

    webView.navigationDelegate = self
    webView.uiDelegate = self
    webView.allowsBackForwardNavigationGestures = true
    webView.isInspectable = true
    webView.setAccessibilityLabel(String(localized: .viewerPage))
    webView.menuItems = { [weak self] in self.map { $0.viewer.menuItems(for: $0) } ?? [] }
    webView.onFind = { [weak self] sender in self?.viewer.viewController.performTextFinderAction(sender) }

    let metadataChanged: @Sendable (WKWebView, Any) -> Void = { [weak self] _, _ in
      MainActor.assumeIsolated {
        guard let self else { return }

        viewer.livePages.pageMetadataChanged(self)
      }
    }
    let navigationChanged: @Sendable (WKWebView, Any) -> Void = { [weak self] _, _ in
      MainActor.assumeIsolated {
        guard let self, viewer.shownPage === self else { return }

        viewer.viewController.refreshNavigation()
      }
    }
    // An address that changes with nothing loading is a move within the document, which starts no load.
    let moved: @Sendable (WKWebView, Any) -> Void = { [weak self] webView, _ in MainActor.assumeIsolated { if !webView.isLoading { self?.signal(.start, false) } } }

    observations = [
      webView.observe(\.title, changeHandler: metadataChanged), webView.observe(\.url, changeHandler: metadataChanged), webView.observe(\.url, changeHandler: moved),
      webView.observe(\.canGoBack, changeHandler: navigationChanged), webView.observe(\.canGoForward, changeHandler: navigationChanged)
    ]
  }

  /// Capture starts before the page's scripts run. The reader loads on the first request in the isolated world.
  private static func configuration(artifacts: ArtifactSchemeHandler) -> WKWebViewConfiguration {
    let configuration = WKWebViewConfiguration()

    configuration.applicationNameForUserAgent = safariName
    configuration.setURLSchemeHandler(artifacts, forURLScheme: LocalArtifact.scheme)
    configuration.userContentController.addUserScript(WKUserScript(source: captureScript, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
    configuration.userContentController.addUserScript(WKUserScript(source: "performance.setResourceTimingBufferSize(2000)", injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world))
    return configuration
  }

  /// The installed Safari's name in a user agent, since without a Safari version some sites serve their fallback for unknown browsers.
  /// Nil keeps WebKit's own, which names no browser.
  static let safariName: String? = {
    let safari = URL(filePath: "/Applications/Safari.app")
    guard let version = Bundle(url: safari)?.infoDictionary?["CFBundleShortVersionString"] as? String else {
      log.error("Could not read Safari's version from \(safari.path, privacy: .public), so pages see WebKit's user agent without one")
      return nil
    }

    // Safari has kept its WebKit build at 605.1.15 since 2018.
    return "Version/\(version) Safari/605.1.15"
  }()

  private static func blankItemId(_ id: String) -> String { "page:blank:\(id)" }

  private static func script(_ name: String) -> String {
    guard let url = Bundle.main.url(forResource: name, withExtension: "js") else {
      fatalError("\(name).js is missing from the app bundle; scripts/update-page-scripts.sh copies it in")
    }

    do {
      return try String(contentsOf: url, encoding: .utf8)
    } catch {
      fatalError("\(name).js could not be read from the app bundle: \(error.localizedDescription)")
    }
  }

  // MARK: Loading

  /// A file page may read `folder`, so its scripts and images load.
  func load(_ url: URL, readAccess folder: URL) {
    if url.isFileURL {
      let isInside = url.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path + "/")
      webView.loadFileURL(url, allowingReadAccessTo: isInside ? folder : url.deletingLastPathComponent())
    } else {
      webView.load(URLRequest(url: url))
    }
  }

  /// Returns whether a load started within `bound`, and once it has ended. A load the API asked for shows as loading at once; a step
  /// back or forward, or one a script schedules, only once it starts; a move within the document never does. A load that failed throws its reason.
  @discardableResult
  func loaded(startingWithin bound: Duration = .seconds(1), timeout: Duration = .seconds(30)) async throws -> Bool {
    if !webView.isLoading {
      guard try await wait(for: .start, within: bound) else { return false }
    }

    // The load can end before this resumes.
    if webView.isLoading {
      guard try await wait(for: .end, within: timeout) else { throw ToolFailure("\(webView.url?.absoluteString ?? "The page") was still loading after \(timeout.components.seconds) s.") }
    }

    if let loadFailure { throw ToolFailure(loadFailure) }

    return true
  }

  /// Waits until the page's next load starts or ends, and says whether it did before `bound` passed.
  private func wait(for event: LoadEvent, within bound: Duration) async throws -> Bool {
    nextWaiter += 1
    let id = nextWaiter
    let timer = Task { [weak self] in
      do {
        try await Task.sleep(for: bound)
      } catch {
        return
      }

      self?.resume(id, false)
    }
    defer { timer.cancel() }

    let happened = await withTaskCancellationHandler {
      await withCheckedContinuation { waiters.append(LoadWaiter(id: id, event: event, continuation: $0)) }
    } onCancel: {
      Task { @MainActor [weak self] in self?.resume(id, false) }
    }

    try Task.checkCancellation()
    return happened
  }

  private func resume(_ id: Int, _ happened: Bool) {
    guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }

    waiters.remove(at: index).continuation.resume(returning: happened)
  }

  private func signal(_ event: LoadEvent, _ happened: Bool = true) {
    let ready = waiters.filter { $0.event == event }
    waiters.removeAll { $0.event == event }
    ready.forEach { $0.continuation.resume(returning: happened) }
  }

  /// A load ends once nothing else loads after it, as the page that says why a load failed does.
  private func ended() {
    if !webView.isLoading { signal(.end) }
  }

  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    if navigation !== failurePage {
      loadFailure = nil
      cannotConnect = false
    }

    signal(.start)
  }

  /// A finished load says which site the page is on. The page that reports a failed load does not count as one.
  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    viewer.livePages.pageLoaded(self, isFailure: navigation === failurePage)
    ended()
  }

  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
    failed(error)
    ended()
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
    failed(error)
    ended()
  }

  /// The page says why it did not load, in place of a blank one.
  private func failed(_ error: any Error) {
    let error = error as NSError
    // A load another one replaced, or one that became a download.
    guard error.code != NSURLErrorCancelled, !(error.domain == "WebKitErrorDomain" && error.code == 102) else { return }

    let address = (error.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.absoluteString ?? error.userInfo[NSURLErrorFailingURLStringErrorKey] as? String ?? webView.url?.absoluteString ?? ""
    let escaped = { (text: String) in text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;") }

    loadFailure = "\(address) did not load: \(error.localizedDescription)"
    cannotConnect = error.domain == NSURLErrorDomain && error.code == NSURLErrorCannotConnectToHost
    let heading = escaped(String(localized: .viewerPageNotLoaded))
    failurePage = webView.loadHTMLString("""
      <!doctype html><meta name="color-scheme" content="light dark"><title>\(heading)</title>
      <body style="font: 13px -apple-system; margin: 22vh auto 0; max-width: 420px; padding: 0 24px; text-align: center">
      <h1 style="font-size: 20px; font-weight: 600">\(heading)</h1><p>\(escaped(error.localizedDescription))</p><p style="opacity: 0.6; word-break: break-all">\(escaped(address))</p>
      """, baseURL: URL(string: address))
  }

  /// A page whose process quits loads again, unless it quit three times within 30 seconds.
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    crashes = crashes.filter { $0.timeIntervalSinceNow > -30 } + [.now]
    guard crashes.count >= 3 else {
      webView.reload()
      return
    }

    failed(NSError(domain: NSURLErrorDomain, code: NSURLErrorUnknown, userInfo: [NSLocalizedDescriptionKey: String(localized: .viewerPageKeepsQuitting), NSURLErrorFailingURLErrorKey: webView.url as Any]))
  }

  // MARK: Windows and dialogs

  /// A window the page opens becomes a page of its own, unless a Command-click opened it.
  func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
    guard opensOutside(navigationAction) else { return viewer.openPage(isUsers: isUsers, configuration: configuration).webView }

    return nil
  }

  /// Command-click opens the link in the user's browser.
  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
    opensOutside(action) ? .cancel : .allow
  }

  /// Only web addresses leave, so a page cannot open an app or a custom scheme through a click its script made.
  private func opensOutside(_ action: WKNavigationAction) -> Bool {
    guard action.navigationType == .linkActivated, action.modifierFlags.contains(.command), let url = action.request.url,
          ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return false }

    NSWorkspace.shared.open(url)
    return true
  }

  func webViewDidClose(_ webView: WKWebView) { viewer.close(self) }

  /// The window to put a sheet on: only when someone can see it and no tool call is waiting on the page.
  private var sheetWindow: NSWindow? { driving == 0 && webView.window?.isVisible == true ? webView.window : nil }

  private var dialogTitle: String { webView.url?.host() ?? String(localized: .viewerDialogThisPage) }

  func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
    guard let window = sheetWindow else { return noteDismissed("an alert saying \"\(message)\"") }

    let alert = NSAlert()

    alert.messageText = dialogTitle
    alert.informativeText = message
    alert.addButton(withTitle: String(localized: .commonOk))
    openDialogs += 1
    defer { openDialogs -= 1 }

    await alert.beginSheetModal(for: window)
  }

  func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
    guard let window = sheetWindow else {
      noteDismissed("a confirmation asking \"\(message)\", which was canceled")
      return false
    }

    openDialogs += 1
    defer { openDialogs -= 1 }

    return await confirm(dialogTitle, detail: message, confirm: String(localized: .commonOk), on: window)
  }

  func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
    guard let window = sheetWindow else {
      noteDismissed("a prompt asking \"\(prompt)\", which was canceled")
      return nil
    }

    openDialogs += 1
    defer { openDialogs -= 1 }

    return await askText(dialogTitle, detail: prompt, initial: defaultText ?? "", confirm: String(localized: .commonOk), on: window)
  }

  func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
    guard let window = sheetWindow else {
      noteDismissed("a file chooser, which was canceled")
      return nil
    }

    let panel = NSOpenPanel()

    panel.allowsMultipleSelection = parameters.allowsMultipleSelection
    panel.canChooseDirectories = parameters.allowsDirectories
    openDialogs += 1
    defer { openDialogs -= 1 }

    return await panel.beginSheetModal(for: window) == .OK ? panel.urls : nil
  }

  /// What the page raised while a tool call drove it, for that call's reply.
  func takeDialogNotes() -> [String] {
    defer {
      dismissedDialogs = []
      moreDismissedDialogs = 0
    }

    let notes = dismissedDialogs.map { "The page showed \($0)." }
    return moreDismissedDialogs == 0 ? notes : notes + ["The page showed \(moreDismissedDialogs) more dialogs, which were dismissed."]
  }

  private func noteDismissed(_ note: String) {
    guard dismissedDialogs.count < 5 else { return moreDismissedDialogs += 1 }

    dismissedDialogs.append(note)
  }

  /// A picture of the page as shown, for its item's thumbnail.
  func snapshot() async -> NSImage? {
    let configuration = WKSnapshotConfiguration()
    configuration.snapshotWidth = 480

    do {
      return try await webView.takeSnapshot(configuration: configuration)
    } catch {
      log.error("Could not take a picture of \(self.url?.absoluteString ?? "a blank page", privacy: .public): \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }
}

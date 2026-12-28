import AppKit
import TheseusCore
import ToolPages

/// Holds an applet's view in a Viewer tab: the runner's scene, drawn by ExtensionKit's remote view. A failed build lays its errors
/// over the running view.
final class AppletPageView: NSView, NSMenuItemValidation {
  enum Status: Equatable {
    /// The first build is running or loading, so there is nothing to show yet.
    case building
    case running
    case errors([CompilerDiagnostic], output: String)
    case stopped(title: String, detail: String)
    /// An applet crashed the runner, and the notice offers to restart it.
    case crashed(detail: String)
    /// Neither the Command Line Tools nor Xcode is installed, and the notice offers Apple's installer.
    case toolsMissing
    /// The approval page of an applet the user has not approved: a line per capability, then why it asks. `vouch` is how the
    /// checkbox that lets Claude read and control the applet starts, nil for a manifest that cannot be approved.
    case approval(name: String, lines: [String], reason: String, folder: String, hashes: [String: String]?, vouch: Bool?)
  }

  var status = Status.building {
    didSet { if status != oldValue { showStatus() } }
  }
  /// Shows the bar that says the sources changed outside Claude, with the button that vouches for them again.
  var vouchIsStale = false {
    didSet {
      guard vouchIsStale != oldValue else { return }

      vouchBar.isHidden = !vouchIsStale
      remoteAtTop.isActive = !vouchIsStale
      remoteBelowBar.isActive = vouchIsStale
    }
  }
  var onVouch: () -> Void = {}
  /// Whether the approval page's checkbox lets Claude read and control the applet.
  var vouchChecked: Bool { notice.vouchChecked }
  var liveChecked: Bool { notice.liveChecked }
  /// Opens a source file at a line of a compiler error.
  var onOpen: (URL, Int?) -> Void = { _, _ in }
  var onRestart: () -> Void = {}
  var onApprove: () -> Void = {}
  var onCancel: () -> Void = {}
  var menuItems: () -> [NSMenuItem] = { [] }
  var onPresentationChange: () -> Void = {}
  private(set) var isPresented = false
  /// Copy, Cut or Paste while the applet has focus. The runner has no clipboard, so Theseus runs them.
  var onClipboard: (ClipboardAction) -> Void = { _ in }

  var onInput: () -> Void = {}

  /// Every page alive, so the input monitor passes over windows that hold none.
  private static let livePages = NSHashTable<AppletPageView>.weakObjects()

  /// The runner can't see input in its remote view, so a click or key aimed at a scene is timed here.
  private static let inputMonitor: Any? = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { event in
    guard let window = event.window else { return event }

    let pages = livePages.allObjects.filter { $0.window === window }
    guard !pages.isEmpty else { return event }

    var target: NSView?

    if event.type == .keyDown {
      target = window.firstResponder as? NSView
    } else if let content = window.contentView {
      let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
      target = content.hitTest(point)
    }

    guard let target, let page = pages.first(where: { target.isDescendant(of: $0.remote) }) else { return event }

    // ExtensionKit's remote view takes Command-C, X and V before the responder chain, so `copy(_:)` never sees them from the keyboard.
    let actions: [String: ClipboardAction] = ["c": .copy, "x": .cut, "v": .paste]

    if event.type == .keyDown, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, let action = event.charactersIgnoringModifiers.flatMap({ actions[$0] }) {
      page.onClipboard(action)
      return nil
    }

    if event.type != .keyDown || !event.isARepeat { page.onInput() }

    return event
  }

  @objc func copy(_ sender: Any?) { onClipboard(.copy) }
  @objc func cut(_ sender: Any?) { onClipboard(.cut) }
  @objc func paste(_ sender: Any?) { onClipboard(.paste) }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    guard let action = menuItem.action, [#selector(copy(_:)), #selector(cut(_:)), #selector(paste(_:))].contains(action) else { return true }

    return status == .running
  }

  /// ExtensionKit's view of the scene, which takes the keyboard for the applet.
  let remote: NSView
  let drop = AppletDropView()
  private let spinner = NSProgressIndicator()
  /// Shown under the spinner while the shared module cache is empty, since that first compile takes about 20 seconds.
  private let firstBuild = NSTextField(labelWithString: String(localized: .appletFirstBuild))
  private let notice = AppletNotice()
  private let vouchBar: NSStackView
  private let remoteAtTop: NSLayoutConstraint
  private let remoteBelowBar: NSLayoutConstraint

  init(identifier: String, remote: NSView) {
    self.remote = remote

    let staleLabel = NSTextField(labelWithString: String(localized: .appletVouchStale))
    let allow = NSButton(title: String(localized: .appletVouchAllow), target: nil, action: nil)
    let row = NSStackView(views: [staleLabel, allow])
    let separator = NSBox()

    staleLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    staleLabel.lineBreakMode = .byTruncatingTail
    staleLabel.toolTip = staleLabel.stringValue
    staleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
    staleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    allow.controlSize = .small
    row.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
    separator.boxType = .separator
    vouchBar = NSStackView(views: [row, separator])
    vouchBar.orientation = .vertical
    vouchBar.alignment = .width
    vouchBar.spacing = 0
    vouchBar.isHidden = true
    remoteAtTop = remote.topAnchor.constraint(equalTo: vouchBar.topAnchor)
    remoteBelowBar = remote.topAnchor.constraint(equalTo: vouchBar.bottomAnchor)
    super.init(frame: .zero)

    allow.target = self
    allow.action = #selector(vouchClicked)
    spinner.style = .spinning
    spinner.controlSize = .small
    spinner.isDisplayedWhenStopped = false
    firstBuild.font = .preferredFont(forTextStyle: .callout)
    firstBuild.textColor = .secondaryLabelColor
    firstBuild.isHidden = true

    for view in [vouchBar, remote, drop, spinner, firstBuild, notice] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }

    // The remote view asks for its content's size and hugs it, which would resize the Viewer, so the tab sets the size. It starts
    // below the vouch bar while that shows.
    let fill = [remote.widthAnchor.constraint(equalTo: widthAnchor), remote.bottomAnchor.constraint(equalTo: bottomAnchor), remoteAtTop]

    NSLayoutConstraint.activate(fill + [
      vouchBar.leadingAnchor.constraint(equalTo: leadingAnchor), vouchBar.trailingAnchor.constraint(equalTo: trailingAnchor), vouchBar.topAnchor.constraint(equalTo: topAnchor),
      remote.leadingAnchor.constraint(equalTo: leadingAnchor),
      drop.leadingAnchor.constraint(equalTo: remote.leadingAnchor), drop.trailingAnchor.constraint(equalTo: remote.trailingAnchor),
      drop.topAnchor.constraint(equalTo: remote.topAnchor), drop.bottomAnchor.constraint(equalTo: remote.bottomAnchor),
      spinner.centerXAnchor.constraint(equalTo: centerXAnchor), spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
      firstBuild.centerXAnchor.constraint(equalTo: centerXAnchor), firstBuild.topAnchor.constraint(equalTo: spinner.bottomAnchor, constant: 8),
      notice.leadingAnchor.constraint(equalTo: leadingAnchor), notice.trailingAnchor.constraint(equalTo: trailingAnchor),
      notice.topAnchor.constraint(equalTo: topAnchor), notice.bottomAnchor.constraint(equalTo: bottomAnchor)
    ])

    notice.onOpen = { [unowned self] file, line in onOpen(file, line) }
    notice.onRestart = { [unowned self] in onRestart() }
    notice.onApprove = { [unowned self] in onApprove() }
    notice.onCancel = { [unowned self] in onCancel() }
    _ = Self.inputMonitor
    Self.livePages.add(self)
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel(String(localized: .appletLabel))
    setAccessibilityIdentifier(identifier)
    showStatus()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("AppletPageView is built in code") }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    let center = NotificationCenter.default
    for name in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification] {
      center.removeObserver(self, name: name, object: nil)

      if let window {
        center.addObserver(self, selector: #selector(windowChanged(_:)), name: name, object: window)
      }
    }

    updatePresentation()
  }

  override func viewDidHide() {
    super.viewDidHide()
    updatePresentation()
  }

  override func viewDidUnhide() {
    super.viewDidUnhide()
    updatePresentation()
  }

  override func layout() {
    super.layout()
    updatePresentation()
  }

  @objc private func windowChanged(_ notification: Notification) {
    updatePresentation(gainedFocus: notification.name == NSWindow.didBecomeKeyNotification)
  }

  private func updatePresentation(gainedFocus: Bool = false) {
    let visible = window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor && !visibleRect.isEmpty
    guard visible != isPresented || (visible && gainedFocus) else { return }

    isPresented = visible
    onPresentationChange()
  }

  /// A scene came up. ExtensionKit puts its view inside the remote view, hugging its content, so that hugging gives way too.
  func remoteActivated() {
    for view in remote.subviews {
      view.setContentHuggingPriority(.init(1), for: .horizontal)
      view.setContentHuggingPriority(.init(1), for: .vertical)
      view.setContentCompressionResistancePriority(.init(1), for: .horizontal)
      view.setContentCompressionResistancePriority(.init(1), for: .vertical)
    }
  }

  private func showStatus() {
    firstBuild.isHidden = true

    switch status {
    case .building:
      notice.isHidden = true
      spinner.startAnimation(nil)
      firstBuild.isHidden = !Self.moduleCacheEmpty()
    case .running:
      notice.isHidden = true
      spinner.stopAnimation(nil)
    case .errors(let diagnostics, let output):
      spinner.stopAnimation(nil)
      notice.show(errors: diagnostics, output: output)
    case .stopped(let title, let detail):
      spinner.stopAnimation(nil)
      notice.show(title: title, detail: detail)
    case .crashed(let detail):
      spinner.stopAnimation(nil)
      notice.show(title: String(localized: .appletStateCrashed), detail: detail, restartable: true)
    case .toolsMissing:
      spinner.stopAnimation(nil)
      notice.showToolsMissing()
    case .approval(let name, let lines, let reason, let folder, let hashes, let vouch):
      spinner.stopAnimation(nil)
      notice.showApproval(name: name, lines: lines, reason: reason, folder: folder, canOpen: hashes != nil, vouch: hashes == nil ? nil : vouch)
    }
  }

  @objc private func vouchClicked() { onVouch() }

  private static func moduleCacheEmpty() -> Bool {
    do {
      return try FileManager.default.contentsOfDirectory(atPath: PoolRunner.moduleCache.path).isEmpty
    } catch {
      // A missing folder means no build has run yet.
      return true
    }
  }

  /// A right click on the tab's notice shows the item's menu; the applet's own view takes its clicks in the runner.
  override func menu(for event: NSEvent) -> NSMenu? {
    let menu = NSMenu()

    menu.items = menuItems()
    return menu.items.isEmpty ? nil : menu
  }
}

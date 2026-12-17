import AppKit
import ArtifactWire
import TheseusCore

/// Shows a native artifact's frames and sends its helper the mouse, keys and scrolling the tab gets, measured from the top left corner.
/// A failed build lays its errors over the last good frame; a helper that quit or could not start shows why, with a Restart button.
final class NativePageView: NSView {
  enum Status: Equatable {
    /// The first build is running, so there is nothing to show yet.
    case building
    case running
    case errors([CompilerDiagnostic], output: String)
    case stopped(title: String, detail: String)
  }

  var status = Status.building {
    didSet { if status != oldValue { showStatus() } }
  }
  var send: (HostMessage) -> Void = { _ in }
  var onRestart: () -> Void = {}
  /// Opens a source file at a line of a compiler error.
  var onOpen: (URL, Int?) -> Void = { _, _ in }
  var menuItems: () -> [NSMenuItem] = { [] }
  /// A fixed size for the artifact, which the tab scales down to fit and centers; nil fills the tab.
  var viewport: NSSize? {
    didSet {
      sendSize()
      sendPlacement()
      needsLayout = true
    }
  }
  /// The artifact's size in its own points.
  var artifactSize: NSSize { viewport ?? bounds.size }
  /// How much smaller than life a fixed-size artifact shows.
  private var fit: Double { viewport.map { min(1, bounds.width / max($0.width, 1), bounds.height / max($0.height, 1)) } ?? 1 }
  /// Where a fixed-size artifact's left edge sits.
  private var inset: Double { viewport.map { ((bounds.width - $0.width * fit) / 2).rounded() } ?? 0 }
  private(set) var image: CGImage?
  private(set) var imageScale = 2.0
  private let picture = CALayer()
  private let spinner = NSProgressIndicator()
  private let notice = NativeNotice()
  private var wasSeen = false
  private var windowObservers: [any NSObjectProtocol] = []
  /// Watches for a change of active app, which places or parks the helper's window.
  private var activation: any NSObjectProtocol = NSObject()
  private var placement: Placement?
  /// Where the user right-clicked, kept until the helper says whether the artifact showed a menu there.
  private var rightClick: NSPoint?

  override var acceptsFirstResponder: Bool { true }

  init() {
    super.init(frame: .zero)

    wantsLayer = true
    picture.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(picture)
    spinner.style = .spinning
    spinner.controlSize = .small
    spinner.isDisplayedWhenStopped = false

    for view in [spinner, notice] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }

    NSLayoutConstraint.activate([
      spinner.centerXAnchor.constraint(equalTo: centerXAnchor), spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
      notice.leadingAnchor.constraint(equalTo: leadingAnchor), notice.trailingAnchor.constraint(equalTo: trailingAnchor),
      notice.topAnchor.constraint(equalTo: topAnchor), notice.bottomAnchor.constraint(equalTo: bottomAnchor)
    ])

    notice.onOpen = { [unowned self] file, line in onOpen(file, line) }
    notice.onRestart = { [unowned self] in onRestart() }
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel(String(localized: .nativeArtifactLabel))
    showStatus()
    activation = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.sendPlacement() }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("NativePageView is built in code") }

  isolated deinit {
    windowObservers.forEach(NotificationCenter.default.removeObserver)
    NSWorkspace.shared.notificationCenter.removeObserver(activation)
  }

  func show(_ image: CGImage, scale: Double) {
    self.image = image
    imageScale = scale
    picture.contents = image
    needsLayout = true
  }

  /// A frame keeps its own size at the top left corner until one drawn for the view's new size arrives.
  override func layout() {
    super.layout()
    guard let image else { return }

    let size = NSSize(width: Double(image.width) / imageScale * fit, height: Double(image.height) / imageScale * fit)

    picture.frame = NSRect(x: inset, y: bounds.height - size.height, width: size.width, height: size.height)
  }

  private func showStatus() {
    switch status {
    case .building:
      notice.isHidden = true
      spinner.startAnimation(nil)
    case .running:
      notice.isHidden = true
      spinner.stopAnimation(nil)
    case .errors(let diagnostics, let output):
      spinner.stopAnimation(nil)
      notice.show(errors: diagnostics, output: output)
    case .stopped(let title, let detail):
      spinner.stopAnimation(nil)
      notice.show(title: title, detail: detail)
    }
  }

  // MARK: Size and appearance

  /// Tells a helper that has just started how large the tab is, how it looks and whether anyone sees it.
  func announce() {
    sendAppearance()
    sendSize()
    wasSeen = isSeen
    send(.visible(isSeen))
    // A new helper starts parked.
    placement = nil
    sendPlacement()
  }

  /// The tab is the one showing, in a window some of which is on screen.
  private var isSeen: Bool { window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor }

  private func sendVisibility() {
    sendPlacement()
    guard isSeen != wasSeen else { return }

    wasSeen = isSeen
    send(.visible(isSeen))
  }

  /// Puts the helper's unseen window over the artifact so the menus, popovers and sheets it opens land on the tab. The helper's
  /// window floats, since a background app cannot order a window above the active app's, so it is placed only while this is the
  /// frontmost window of the active app and parked otherwise, taking its popovers and sheets with it. Frontmost rather than main,
  /// since an open sheet of the artifact takes main and key status from this window. A helper is the active app while its popover
  /// is in use, which counts as Theseus being active.
  private func sendPlacement() {
    var placement: Placement?
    let front = NSWorkspace.shared.frontmostApplication
    let isActive = front?.processIdentifier == getpid() || front?.executableURL?.resolvingSymlinksInPath() == ArtifactHelper.executable.resolvingSymlinksInPath()
    let isFrontmost = isActive && NSApp.orderedWindows.first { $0.isVisible && !($0 is NSPanel) } === window

    if let window, isFrontmost, window.isOnActiveSpace, !isHiddenOrHasHiddenAncestor {
      let corner = window.convertPoint(toScreen: convert(NSPoint(x: inset, y: bounds.height), to: nil))

      placement = Placement(x: corner.x, top: corner.y)
    }

    guard placement != self.placement else { return }

    self.placement = placement
    send(.place(placement))
  }

  override func viewDidHide() {
    super.viewDidHide()
    sendVisibility()
  }

  override func viewDidUnhide() {
    super.viewDidUnhide()
    sendVisibility()
  }

  private func sendSize() {
    guard let window, artifactSize.width >= 1, artifactSize.height >= 1 else { return }

    send(.resize(width: artifactSize.width, height: artifactSize.height, scale: window.backingScaleFactor))
  }

  private func sendAppearance() { send(.appearance(isDark: effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)) }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    sendSize()
    sendPlacement()
  }

  override func setFrameOrigin(_ newOrigin: NSPoint) {
    super.setFrameOrigin(newOrigin)
    sendPlacement()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    sendSize()
    windowObservers.forEach(NotificationCenter.default.removeObserver)
    windowObservers = []

    if let window {
      let center = NotificationCenter.default
      let changes = [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification]
      windowObservers = changes.map { name in center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.sendVisibility() } } }
    }

    sendVisibility()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    sendSize()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    sendAppearance()
  }

  // MARK: Input

  /// Where an event is in the artifact's own points, measured from its top left corner.
  private func artifactPoint(_ event: NSEvent) -> NSPoint {
    let point = convert(event.locationInWindow, from: nil)

    return NSPoint(x: (point.x - inset) / fit, y: (bounds.height - point.y) / fit)
  }

  private func mouse(_ phase: MouseInput.Phase, _ event: NSEvent, isRight: Bool = false) {
    let point = artifactPoint(event)

    send(.mouse(MouseInput(phase: phase, x: point.x, y: point.y, clicks: event.clickCount, isRight: isRight, modifiers: event.modifierFlags.rawValue)))
  }

  private func key(_ event: NSEvent) {
    send(.key(KeyInput(isDown: event.type == .keyDown, characters: event.characters ?? "", charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "", keyCode: event.keyCode, modifiers: event.modifierFlags.rawValue, isRepeat: event.isARepeat)))
  }

  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    // Whatever the press opens should open over the tab as it is now, after any move no notification reported.
    sendPlacement()
    mouse(.down, event)
  }

  override func mouseDragged(with event: NSEvent) { mouse(.dragged, event) }
  override func mouseUp(with event: NSEvent) { mouse(.up, event) }

  /// A right click goes to the artifact; when it shows no menu of its own, the item's menu shows instead.
  override func rightMouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    sendPlacement()
    rightClick = convert(event.locationInWindow, from: nil)
    mouse(.down, event, isRight: true)
  }

  override func rightMouseDragged(with event: NSEvent) { mouse(.dragged, event, isRight: true) }
  override func rightMouseUp(with event: NSEvent) { mouse(.up, event, isRight: true) }

  /// The helper's answer to the last right click.
  func contextMenu(shown: Bool) {
    guard let point = rightClick else { return }

    rightClick = nil
    guard !shown else { return }

    let menu = NSMenu()

    menu.items = menuItems()
    menu.popUp(positioning: nil, at: point, in: self)
  }

  /// A click elsewhere in Theseus closes the artifact's popovers and menu, as a click in another app would.
  override func resignFirstResponder() -> Bool {
    send(.dismiss)
    return super.resignFirstResponder()
  }
  override func mouseMoved(with event: NSEvent) { mouse(.moved, event) }
  override func keyDown(with event: NSEvent) { key(event) }
  override func keyUp(with event: NSEvent) { key(event) }

  /// The editing shortcuts go to the artifact while it has the keyboard; every other shortcut stays the app's.
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    let editing: Set = ["a", "c", "v", "x", "z"]
    guard window?.firstResponder === self, event.type == .keyDown, event.modifierFlags.intersection([.command, .control, .option]) == .command,
          editing.contains(event.charactersIgnoringModifiers?.lowercased() ?? "") else { return super.performKeyEquivalent(with: event) }

    key(event)
    return true
  }

  /// A wheel's deltas count lines, a trackpad's points.
  override func scrollWheel(with event: NSEvent) {
    let point = artifactPoint(event)
    let unit = event.hasPreciseScrollingDeltas ? 1.0 : 16

    send(.scroll(ScrollInput(x: point.x, y: point.y, deltaX: -event.scrollingDeltaX * unit, deltaY: -event.scrollingDeltaY * unit)))
  }
}

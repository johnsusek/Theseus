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
  private var occlusion: (any NSObjectProtocol)?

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
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("NativePageView is built in code") }

  isolated deinit {
    if let occlusion { NotificationCenter.default.removeObserver(occlusion) }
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
  }

  /// The tab is the one showing, in a window some of which is on screen.
  private var isSeen: Bool { window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor }

  private func sendVisibility() {
    guard isSeen != wasSeen else { return }

    wasSeen = isSeen
    send(.visible(isSeen))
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
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    sendSize()

    if let occlusion { NotificationCenter.default.removeObserver(occlusion) }

    occlusion = window.map { window in
      NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.sendVisibility() } }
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

  private func mouse(_ phase: MouseInput.Phase, _ event: NSEvent) {
    let point = artifactPoint(event)

    send(.mouse(MouseInput(phase: phase, x: point.x, y: point.y, clicks: event.clickCount, modifiers: event.modifierFlags.rawValue)))
  }

  private func key(_ event: NSEvent) {
    send(.key(KeyInput(isDown: event.type == .keyDown, characters: event.characters ?? "", charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "", keyCode: event.keyCode, modifiers: event.modifierFlags.rawValue, isRepeat: event.isARepeat)))
  }

  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    mouse(.down, event)
  }

  override func mouseDragged(with event: NSEvent) { mouse(.dragged, event) }
  override func mouseUp(with event: NSEvent) { mouse(.up, event) }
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

  override func menu(for event: NSEvent) -> NSMenu? {
    let menu = NSMenu()

    menu.items = menuItems()
    return menu.items.isEmpty ? nil : menu
  }
}

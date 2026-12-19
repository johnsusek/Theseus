import AppKit
import TheseusCore

/// Holds an extension's view in a Viewer tab: the runner's scene, drawn by ExtensionKit's remote view. A failed build lays its errors
/// over the running view.
final class ExtensionPageView: NSView {
  enum Status: Equatable {
    /// The first build is running or loading, so there is nothing to show yet.
    case building
    case running
    case errors([CompilerDiagnostic], output: String)
    case stopped(title: String, detail: String, restartable: Bool = false)
    /// A native artifact crashed the runner, and the notice offers to restart it.
    case crashed(detail: String)
    /// The approval page of an artifact whose manifest Theseus did not write: a line per capability, then why it asks.
    case approval(name: String, lines: [String], folder: String, canOpen: Bool)
  }

  var status = Status.building {
    didSet { if status != oldValue { showStatus() } }
  }
  /// Opens a source file at a line of a compiler error.
  var onOpen: (URL, Int?) -> Void = { _, _ in }
  var onRestart: () -> Void = {}
  var onApprove: () -> Void = {}
  /// Nil leaves Cancel off the approval page, as in a sidebar list.
  var onCancel: (() -> Void)?
  var menuItems: () -> [NSMenuItem] = { [] }
  /// The view came into a window or left one.
  var onWindow: () -> Void = {}
  /// Copy, Cut or Paste while the app has focus. The runner has no clipboard, so Theseus runs them.
  var onClipboard: (ClipboardAction) -> Void = { _ in }

  enum ClipboardAction { case copy, cut, paste }

  /// Command-C, X and V reach the app's text fields only through Theseus, so they are taken before the remote view gets them.
  private static let clipboardKeys: Any? = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
    let actions: [String: ClipboardAction] = ["c": .copy, "x": .cut, "v": .paste]
    guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, let action = event.charactersIgnoringModifiers.flatMap({ actions[$0] }) else { return event }

    var view = event.window?.firstResponder as? NSView

    while let current = view {
      if let page = current as? ExtensionPageView {
        page.onClipboard(action)
        return nil
      }

      view = current.superview
    }

    return event
  }

  @objc func copy(_ sender: Any?) { onClipboard(.copy) }
  @objc func cut(_ sender: Any?) { onClipboard(.cut) }
  @objc func paste(_ sender: Any?) { onClipboard(.paste) }
  /// ExtensionKit's view of the scene, which takes the keyboard for the extension.
  let remote: NSView
  private let spinner = NSProgressIndicator()
  private let notice = ExtensionNotice()

  init(identifier: String, remote: NSView) {
    self.remote = remote
    super.init(frame: .zero)

    spinner.style = .spinning
    spinner.controlSize = .small
    spinner.isDisplayedWhenStopped = false

    for view in [remote, spinner, notice] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }

    // The remote view asks for its content's size and hugs it, which would resize the Viewer, so the tab sets the size.
    let fill = [remote.widthAnchor.constraint(equalTo: widthAnchor), remote.heightAnchor.constraint(equalTo: heightAnchor)]

    NSLayoutConstraint.activate(fill + [
      remote.leadingAnchor.constraint(equalTo: leadingAnchor), remote.topAnchor.constraint(equalTo: topAnchor),
      spinner.centerXAnchor.constraint(equalTo: centerXAnchor), spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
      notice.leadingAnchor.constraint(equalTo: leadingAnchor), notice.trailingAnchor.constraint(equalTo: trailingAnchor),
      notice.topAnchor.constraint(equalTo: topAnchor), notice.bottomAnchor.constraint(equalTo: bottomAnchor)
    ])

    notice.onOpen = { [unowned self] file, line in onOpen(file, line) }
    notice.onRestart = { [unowned self] in onRestart() }
    notice.onApprove = { [unowned self] in onApprove() }
    notice.onCancel = { [unowned self] in onCancel?() }
    _ = Self.clipboardKeys
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel(String(localized: .extensionLabel))
    setAccessibilityIdentifier(identifier)
    showStatus()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ExtensionPageView is built in code") }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    onWindow()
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
    case .stopped(let title, let detail, let restartable):
      spinner.stopAnimation(nil)
      notice.show(title: title, detail: detail, restartable: restartable)
    case .crashed(let detail):
      spinner.stopAnimation(nil)
      notice.show(title: String(localized: .extensionStateCrashed), detail: detail, restartable: true)
    case .approval(let name, let lines, let folder, let canOpen):
      spinner.stopAnimation(nil)
      notice.showApproval(name: name, lines: lines, folder: folder, canOpen: canOpen, canCancel: onCancel != nil)
    }
  }

  /// A right click on the tab's notice shows the item's menu; the extension's own view takes its clicks in the runner.
  override func menu(for event: NSEvent) -> NSMenu? {
    let menu = NSMenu()

    menu.items = menuItems()
    return menu.items.isEmpty ? nil : menu
  }
}

import AppKit

/// The window's place, a toolbar item: the project's folder icon and name, a chevron, then the conversation on screen. Each
/// half opens its popover and stays lit while it is open. The text dims while the window is not main. The optional Project and
/// Session items are breadcrumbs that show one half.
final class TitleBreadcrumb: NSView {
  let project = BreadcrumbSegment(action: #selector(ProjectWindowController.switchProject(_:)))
  let session = BreadcrumbSegment(action: #selector(ProjectWindowController.switchSession(_:)))
  private var mainObservers: [NSObjectProtocol] = []

  init(project showsProject: Bool = true, session showsSession: Bool = true) {
    super.init(frame: .zero)
    let chevron = NSImageView(image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil) ?? NSImage())
    chevron.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
    chevron.contentTintColor = .tertiaryLabelColor
    session.label.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
    session.label.widthAnchor.constraint(lessThanOrEqualToConstant: 360).isActive = true

    let row = NSStackView(views: (showsProject ? [project] : []) + (showsProject && showsSession ? [chevron] : []) + (showsSession ? [session] : []))
    row.spacing = 0
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.topAnchor.constraint(equalTo: topAnchor),
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
      row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
      row.bottomAnchor.constraint(equalTo: bottomAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("TitleBreadcrumb is built in code") }

  isolated deinit {
    for observer in mainObservers { NotificationCenter.default.removeObserver(observer) }
  }

  func show(project name: String, icon: NSImage, session title: String) {
    project.show(name, icon: icon)
    project.toolTip = withShortcut(String(localized: .toolbarSwitchProject), #selector(ProjectWindowController.switchProject(_:)))
    session.show(title, icon: nil)
    session.toolTip = withShortcut(String(localized: .toolbarSwitchSession), #selector(ProjectWindowController.switchSession(_:)))
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    for observer in mainObservers { NotificationCenter.default.removeObserver(observer) }

    mainObservers = []
    dim()

    guard let window else { return }

    mainObservers = [NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification].map { name in
      NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.dim() } }
    }
  }

  private func dim() {
    let isMain = window?.isMainWindow ?? true

    for segment in [project, session] { segment.label.textColor = isMain ? .labelColor : .tertiaryLabelColor }
  }
}

/// One half of the breadcrumb: an optional icon and a name in a button whose bezel shows on hover, and stays while
/// `isOpen`. Clicks anywhere on it reach the button.
final class BreadcrumbSegment: NSButton {
  let label = NSTextField(labelWithString: "")
  private let icon = NSImageView()

  var isOpen = false {
    didSet { showsBorderOnlyWhileMouseInside = !isOpen }
  }

  override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }

  init(action: Selector) {
    super.init(frame: .zero)
    title = ""
    bezelStyle = .accessoryBarAction
    showsBorderOnlyWhileMouseInside = true
    self.action = action
    label.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
    label.lineBreakMode = .byTruncatingTail
    label.cell?.truncatesLastVisibleLine = true

    let row = NSStackView(views: [icon, label])
    row.spacing = 5
    row.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: leadingAnchor),
      row.trailingAnchor.constraint(equalTo: trailingAnchor),
      row.centerYAnchor.constraint(equalTo: centerYAnchor),
      icon.widthAnchor.constraint(equalToConstant: 16),
      icon.heightAnchor.constraint(equalToConstant: 16),
      heightAnchor.constraint(equalToConstant: 28)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("BreadcrumbSegment is built in code") }

  override func hitTest(_ point: NSPoint) -> NSView? { !isHidden && frame.contains(point) ? self : nil }

  /// Opens on mouse-down, as a pop-up button does, so the popover's rows can take a drag that started here.
  override func mouseDown(with event: NSEvent) {
    guard isEnabled else { return }

    sendAction(action, to: target)
  }

  func show(_ name: String, icon image: NSImage?) {
    if label.stringValue != name { label.stringValue = name }

    icon.image = image
    icon.isHidden = image == nil
    setAccessibilityLabel(name)
  }
}

import AppKit

/// The window's place, centered in the toolbar: the project's folder icon and name, a chevron, then the conversation on screen. Each
/// half opens its popover and stays lit while it is open. A half's status strip marks what needs you outside it: another project that
/// needs input, or another session of this project that needs input, failed or is unread. The text dims while the window is not main.
final class TitleBreadcrumb: NSView {
  let project = BreadcrumbSegment(action: #selector(ProjectWindowController.switchProject(_:)))
  let session = BreadcrumbSegment(action: #selector(ProjectWindowController.switchSession(_:)))
  private var mainObservers: [NSObjectProtocol] = []

  init() {
    super.init(frame: .zero)
    let chevron = NSImageView(image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil) ?? NSImage())
    chevron.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
    chevron.contentTintColor = .tertiaryLabelColor
    session.label.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
    session.label.widthAnchor.constraint(lessThanOrEqualToConstant: 360).isActive = true

    let row = NSStackView(views: [project, chevron, session])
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

  func show(project name: String, icon: NSImage, othersWaiting: Bool, session title: String, marks: [StatusMark]) {
    project.show(name, icon: icon, marks: othersWaiting ? [.waiting] : [])
    project.toolTip = String(localized: othersWaiting ? .toolbarSwitchProjectWaiting : .toolbarSwitchProject)
    session.show(title, icon: nil, marks: marks)
    session.toolTip = String(localized: .toolbarSwitchSession)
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

/// One half of the breadcrumb: an optional icon, a name and a status strip in a button whose bezel shows on hover, and stays while
/// `isOpen`. Clicks anywhere on it reach the button.
final class BreadcrumbSegment: NSButton {
  let label = NSTextField(labelWithString: "")
  private let icon = NSImageView()
  private let strip = NSImageView()
  private var marks: [StatusMark]?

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

    let row = NSStackView(views: [icon, label, strip])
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

  func show(_ name: String, icon image: NSImage?, marks: [StatusMark]) {
    if label.stringValue != name { label.stringValue = name }

    icon.image = image
    icon.isHidden = image == nil
    setAccessibilityLabel(([name] + marks.map(\.title)).joined(separator: ", "))
    guard marks != self.marks else { return }

    self.marks = marks
    strip.image = statusStrip(marks, slots: marks.count)
    strip.isHidden = marks.isEmpty
  }
}

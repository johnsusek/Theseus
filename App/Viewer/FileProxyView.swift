import AppKit

/// A file's icon and name that act like a window's proxy icon: dragging it hands the file to another app or the Finder as a copy,
/// and Command-click or Control-click lists the folders that hold it, each of which reveals in the Finder.
final class FileProxyView: NSView, NSDraggingSource {
  var url: URL? { didSet { update() } }
  private let icon = NSImageView()
  private let name = NSTextField(labelWithString: "")
  private var downPoint: NSPoint?

  init() {
    super.init(frame: .zero)
    icon.imageScaling = .scaleProportionallyDown
    name.lineBreakMode = .byTruncatingMiddle
    name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let stack = NSStackView(views: [icon, name])

    stack.spacing = 4
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      icon.widthAnchor.constraint(equalToConstant: 16),
      icon.heightAnchor.constraint(equalToConstant: 16),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
      stack.centerYAnchor.constraint(equalTo: centerYAnchor),
      heightAnchor.constraint(equalToConstant: 22),
      widthAnchor.constraint(greaterThanOrEqualToConstant: 60)
    ])
    setAccessibilityRole(.button)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("FileProxyView is built in code") }

  private func update() {
    guard let url else { return }

    icon.image = NSWorkspace.shared.icon(forFile: url.path)
    name.stringValue = FileManager.default.displayName(atPath: url.path)
    toolTip = url.path
    setAccessibilityLabel(name.stringValue)
  }

  override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }

  override func mouseDown(with event: NSEvent) {
    if event.modifierFlags.contains(.command) {
      showPathMenu(event)
      return
    }

    downPoint = event.locationInWindow
  }

  override func mouseDragged(with event: NSEvent) {
    guard let url, let start = downPoint, hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 3 else { return }

    downPoint = nil

    let item = NSDraggingItem(pasteboardWriter: url as NSURL)

    item.setDraggingFrame(convert(icon.bounds, from: icon), contents: icon.image)
    beginDraggingSession(with: [item], event: event, source: self)
  }

  override func mouseUp(with event: NSEvent) { downPoint = nil }

  override func rightMouseDown(with event: NSEvent) { showPathMenu(event) }

  func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { [.copy, .link] }

  private func showPathMenu(_ event: NSEvent) {
    guard var folder = url else { return }

    let menu = NSMenu()

    while true {
      let item = NSMenuItem(title: FileManager.default.displayName(atPath: folder.path), action: #selector(reveal(_:)), keyEquivalent: "")
      let image = NSWorkspace.shared.icon(forFile: folder.path)

      image.size = NSSize(width: 16, height: 16)
      item.image = image
      item.target = self
      item.representedObject = folder
      menu.addItem(item)

      if folder.path == "/" { break }

      folder = folder.deletingLastPathComponent()
    }

    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.minY - 4), in: self)
  }

  @objc private func reveal(_ sender: NSMenuItem) {
    guard let target = sender.representedObject as? URL else { return }

    NSWorkspace.shared.activateFileViewerSelecting([target])
  }
}

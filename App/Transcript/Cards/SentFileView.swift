import AppKit

/// A file SendUserFile attached, drawn like a file in the Finder: its icon, name, kind and size. It drags out as the file itself,
/// a double-click opens it, and its menu opens, previews, reveals or copies it.
final class SentFileView: NSView, NSDraggingSource {
  static let size = NSSize(width: 300, height: 48)

  private let url: URL
  private let quickLook: (URL) -> Void
  private let exists: Bool
  private var pressed: NSEvent?

  init(_ file: SentFile, quickLook: @escaping (URL) -> Void) {
    url = URL(filePath: file.path)
    self.quickLook = quickLook
    exists = FileManager.default.fileExists(atPath: file.path)
    super.init(frame: NSRect(origin: .zero, size: Self.size))
    toolTip = file.path
    wantsLayer = true
    layer?.cornerRadius = 8
    layer?.borderWidth = 0.5
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel(url.lastPathComponent)

    let icon = NSImageView(image: NSWorkspace.shared.icon(forFile: file.path))
    icon.imageScaling = .scaleProportionallyUpOrDown
    icon.frame = NSRect(x: 8, y: 8, width: 32, height: 32)
    icon.alphaValue = exists ? 1 : 0.4

    let name = NSTextField(labelWithString: url.lastPathComponent)
    name.font = .systemFont(ofSize: NSFont.systemFontSize)
    name.lineBreakMode = .byTruncatingMiddle
    name.frame = NSRect(x: 48, y: 24, width: Self.size.width - 56, height: 17)

    let values = try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey, .fileSizeKey])
    let details = [values?.localizedTypeDescription, values?.fileSize.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }].compactMap(\.self)
    let detail = NSTextField(labelWithString: exists ? details.joined(separator: " \u{00B7} ") : String(localized: .cardFileMissing))
    detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    detail.textColor = exists ? .secondaryLabelColor : .systemRed
    detail.lineBreakMode = .byTruncatingTail
    detail.frame = NSRect(x: 48, y: 8, width: Self.size.width - 56, height: 15)

    for view in [icon, name, detail] { addSubview(view) }
  }

  required init?(coder: NSCoder) { nil }

  override func updateLayer() {
    layer?.backgroundColor = NSColor.quaternarySystemFill.cgColor
    layer?.borderColor = NSColor.separatorColor.cgColor
  }

  override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func mouseDown(with event: NSEvent) {
    pressed = event
    guard event.clickCount == 2, exists else { return }

    NSWorkspace.shared.open(url)
  }

  override func mouseDragged(with event: NSEvent) {
    guard exists, let pressed, hypot(event.locationInWindow.x - pressed.locationInWindow.x, event.locationInWindow.y - pressed.locationInWindow.y) > 3 else { return }

    self.pressed = nil
    let item = NSDraggingItem(pasteboardWriter: url as NSURL)
    item.setDraggingFrame(NSRect(x: 8, y: 8, width: 32, height: 32), contents: NSWorkspace.shared.icon(forFile: url.path))
    beginDraggingSession(with: [item], event: pressed, source: self)
  }

  func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { context == .outsideApplication ? [.copy, .link, .generic] : [.copy, .generic] }

  override func menu(for event: NSEvent) -> NSMenu? {
    let menu = NSMenu()

    for (title, action) in [(String(localized: .changesOpen), #selector(openFile)), (String(localized: .filesQuickLook), #selector(previewFile)), (String(localized: .changesReveal), #selector(revealFile))] {
      menu.addItem(withTitle: title, action: exists ? action : nil, keyEquivalent: "").target = self
    }

    menu.addItem(.separator())
    menu.addItem(withTitle: String(localized: .transcriptCopy), action: exists ? #selector(copyFile) : nil, keyEquivalent: "").target = self
    menu.addItem(withTitle: String(localized: .changesCopyPath), action: #selector(copyPath), keyEquivalent: "").target = self
    return menu
  }

  override func accessibilityPerformPress() -> Bool {
    guard exists else { return false }

    return NSWorkspace.shared.open(url)
  }

  @objc private func openFile() { NSWorkspace.shared.open(url) }

  @objc private func previewFile() { quickLook(url) }

  @objc private func revealFile() { NSWorkspace.shared.activateFileViewerSelecting([url]) }

  @objc private func copyFile() {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.writeObjects([url as NSURL])
  }

  @objc private func copyPath() {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(url.path, forType: .string)
  }
}

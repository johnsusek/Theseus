import AppKit
import Quartz
import QuickLookThumbnailing
import TheseusCore
import TheseusRenderer
import UniformTypeIdentifiers

/// The draft's attachments as a row of tiles across the top of the prompt, each with a button that removes it.
/// A click on a tile opens the attachments in Quick Look at that tile.
final class PromptAttachmentStrip: NSView {
  static let tileSize = 80.0
  var onRemove: (UUID) -> Void = { _ in }
  /// Hands the keyboard back to the draft's text, when the Quick Look panel closes or a key is typed while the strip has it.
  var onLeave: () -> Void = {}
  private let stack = NSStackView()
  private var previews: [any QLPreviewItem] = []
  private lazy var panelControl = {
    let quickLook = QuickLook()
    quickLook.items = { [unowned self] in previews }
    quickLook.sourceFrame = { [unowned self] item in
      guard let index = previews.firstIndex(where: { $0 === item }), index < stack.arrangedSubviews.count else { return nil }

      let tile = stack.arrangedSubviews[index]
      return tile.window?.convertToScreen(tile.convert(tile.bounds, to: nil))
    }
    return quickLook
  }()

  var attachments: [PromptAttachment] = [] {
    didSet {
      guard attachments.map(\.id) != oldValue.map(\.id) else { return }

      panelControl.close()

      for view in stack.arrangedSubviews { view.removeFromSuperview() }

      for (index, attachment) in attachments.enumerated() {
        let tile = AttachmentTile(url: attachment.url, imageData: attachment.imageData, pastedText: attachment.pastedText, side: Self.tileSize, onOpen: { [unowned self] in
          previews = attachments.map(AttachmentPreview.init)
          panelControl.show(at: index, from: self)
        }, onRemove: { [unowned self] in onRemove(attachment.id) })
        stack.addArrangedSubview(tile)
      }
    }
  }

  /// Taking the keyboard is how the strip becomes the Quick Look panel's controller; Tab still skips it.
  override var acceptsFirstResponder: Bool { true }

  override var canBecomeKeyView: Bool { false }

  /// Space and Escape close Quick Look, as in Finder. Any other key goes to the draft's text, so typing goes on with the panel up.
  override func keyDown(with event: NSEvent) {
    if [49, 53].contains(event.keyCode), event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty, panelControl.isShowing { return panelControl.close() }

    onLeave()

    guard let responder = window?.firstResponder, responder !== self else { return super.keyDown(with: event) }

    responder.keyDown(with: event)
  }

  init() {
    super.init(frame: .zero)
    let scroll = NSScrollView()
    scroll.drawsBackground = false
    scroll.hasHorizontalScroller = false
    scroll.verticalScrollElasticity = .none
    scroll.documentView = stack
    stack.spacing = 8
    stack.translatesAutoresizingMaskIntoConstraints = false

    scroll.translatesAutoresizingMaskIntoConstraints = false
    addSubview(scroll)

    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: topAnchor),
      scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
      stack.bottomAnchor.constraint(equalTo: scroll.contentView.bottomAnchor),
      stack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PromptAttachmentStrip is built in code") }

  // Quick Look calls these on the main thread, though AppKit leaves them nonisolated.
  override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { MainActor.assumeIsolated { panelControl.accepts } }

  override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { MainActor.assumeIsolated { panelControl.begin(panel) } }

  override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
    MainActor.assumeIsolated {
      panelControl.end(panel)
      previews = []

      if window?.firstResponder === self { onLeave() }
    }
  }
}

/// A draft's attachment as a Quick Look item. A paste has no file, so its image or text is written to the temporary folder when the panel first asks for it.
final class AttachmentPreview: NSObject, QLPreviewItem {
  private let attachment: PromptAttachment
  /// Nil when a paste's file could not be written.
  lazy var previewItemURL: URL? = attachment.url ?? writePaste()

  var previewItemTitle: String? { attachment.url?.lastPathComponent ?? String(localized: attachment.pastedText == nil ? .promptPastedImage : .promptPastedText) }

  init(_ attachment: PromptAttachment) { self.attachment = attachment }

  private func writePaste() -> URL? {
    let data: Data
    let type: UTType

    switch attachment.content {
    case .image(let bytes, let mediaType):
      data = bytes
      type = UTType(mimeType: mediaType) ?? .png
    case .text(let text):
      data = Data(text.utf8)
      type = .plainText
    case .pdf, .path:
      return nil
    }

    let folder = FileManager.default.temporaryDirectory.appending(path: "Prompt Attachments")
    let url = folder.appending(path: attachment.id.uuidString).appendingPathExtension(type.preferredFilenameExtension ?? "txt")

    // An attachment's content never changes, and writing it again could cut short a preview the panel is reading.
    if FileManager.default.fileExists(atPath: url.path) { return url }

    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try data.write(to: url)
      return url
    } catch {
      log.error("Could not write the pasted attachment \(self.attachment.id, privacy: .public): \(error, privacy: .public)")
      return nil
    }
  }
}

/// An image fills its tile; any other file shows its Quick Look thumbnail or icon over its name, and pasted text a text icon.
/// The draft's tiles have a button that removes them; a sent prompt's, in the transcript, have none.
/// A click opens the tile in Quick Look, and a tile for a file drags out as that file, the way a window's proxy icon does.
final class AttachmentTile: NSView, NSDraggingSource {
  private let picture = NSImageView()
  private let remove = NSButton()
  private let url: URL?
  private let imageData: Data?
  private let onOpen: () -> Void
  private let onRemove: (() -> Void)?
  /// Where the click started, until it becomes a drag.
  private var downPoint: NSPoint?

  /// `url` is nil for an image or text pasted from the clipboard.
  init(url: URL?, imageData: Data?, pastedText: String? = nil, side size: CGFloat, onOpen: @escaping () -> Void, onRemove: (() -> Void)? = nil) {
    self.url = url
    self.imageData = imageData
    self.onOpen = onOpen
    self.onRemove = onRemove
    super.init(frame: .zero)
    let iconSide = (size * 0.6).rounded()
    let well = RoundedFrame(corner: .tile)
    var title = url?.lastPathComponent ?? String(localized: .promptPastedImage)

    if pastedText != nil { title = String(localized: .promptPastedText) }

    toolTip = pastedText.map { String($0.prefix(300)) } ?? url?.lastPathComponent
    setAccessibilityElement(true)
    setAccessibilityRole(.image)
    setAccessibilityLabel(title)

    remove.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: String(localized: .promptRemoveAttachment))?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 14, weight: .regular).applying(.init(paletteColors: [.textBackgroundColor, .secondaryLabelColor])))
    remove.isBordered = false
    remove.imagePosition = .imageOnly
    remove.target = self
    remove.action = #selector(pressRemove)
    remove.toolTip = String(localized: .promptRemoveAttachment)
    remove.isHidden = onRemove == nil

    for view in [well, remove] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }

    wantsLayer = true
    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalToConstant: size),
      heightAnchor.constraint(equalToConstant: size),
      well.topAnchor.constraint(equalTo: topAnchor),
      well.bottomAnchor.constraint(equalTo: bottomAnchor),
      well.leadingAnchor.constraint(equalTo: leadingAnchor),
      well.trailingAnchor.constraint(equalTo: trailingAnchor),
      remove.topAnchor.constraint(equalTo: topAnchor, constant: 2),
      remove.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2)
    ])

    if let imageData {
      well.layer?.contentsGravity = .resizeAspectFill
      well.layer?.contents = NSImage(data: imageData)
      return
    }

    let name = NSTextField(labelWithString: title)
    name.font = .systemFont(ofSize: 9)
    name.textColor = .secondaryLabelColor
    name.alignment = .center
    name.lineBreakMode = .byTruncatingMiddle
    name.translatesAutoresizingMaskIntoConstraints = false
    name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    picture.translatesAutoresizingMaskIntoConstraints = false
    picture.imageScaling = .scaleProportionallyUpOrDown
    well.addSubview(picture)
    well.addSubview(name)
    NSLayoutConstraint.activate([
      picture.topAnchor.constraint(equalTo: well.topAnchor, constant: 6),
      picture.centerXAnchor.constraint(equalTo: well.centerXAnchor),
      picture.widthAnchor.constraint(equalToConstant: iconSide),
      picture.heightAnchor.constraint(equalToConstant: iconSide),
      name.leadingAnchor.constraint(equalTo: well.leadingAnchor, constant: 3),
      name.trailingAnchor.constraint(equalTo: well.trailingAnchor, constant: -3),
      name.bottomAnchor.constraint(equalTo: well.bottomAnchor, constant: -4)
    ])
    guard let url else {
      picture.image = NSWorkspace.shared.icon(for: .plainText)
      return
    }

    picture.image = NSWorkspace.shared.icon(forFile: url.path)
    let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: iconSide, height: iconSide), scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .thumbnail)

    Task { [weak picture] in
      // A file Quick Look has no thumbnail for keeps its icon.
      do {
        picture?.image = try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
      } catch {}
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("AttachmentTile is built in code") }

  nonisolated override var mouseDownCanMoveWindow: Bool { false }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  /// The tile keeps the click so the drag that follows starts here, not as a text selection or a window move around it.
  override func mouseDown(with event: NSEvent) { downPoint = event.locationInWindow }

  /// A release off the tile cancels the click, as on a button.
  override func mouseUp(with event: NSEvent) {
    let isClick = downPoint != nil && bounds.contains(convert(event.locationInWindow, from: nil))
    downPoint = nil

    if isClick { onOpen() }
  }

  override func accessibilityPerformPress() -> Bool {
    onOpen()
    return true
  }

  /// A move of a few points still counts as the click.
  override func mouseDragged(with event: NSEvent) {
    guard let url, let downPoint, hypot(event.locationInWindow.x - downPoint.x, event.locationInWindow.y - downPoint.y) > 3 else { return }

    self.downPoint = nil
    let item = NSDraggingItem(pasteboardWriter: url as NSURL)

    if let image = imageData.flatMap(NSImage.init(data:)) {
      item.setDraggingFrame(bounds, contents: image)
    } else {
      item.setDraggingFrame(picture.convert(picture.bounds, to: self), contents: picture.image)
    }

    beginDraggingSession(with: [item], event: event, source: self)
  }

  func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

  @objc private func pressRemove() { onRemove?() }
}

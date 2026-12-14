import AppKit
import QuickLookThumbnailing
import TheseusCore
import TheseusRenderer

/// The draft's attachments as a row of tiles across the top of the prompt, each with a button that removes it.
final class PromptAttachmentStrip: NSView {
  static let tileSize = 80.0
  var onRemove: (UUID) -> Void = { _ in }
  private let stack = NSStackView()

  var attachments: [PromptAttachment] = [] {
    didSet {
      guard attachments.map(\.id) != oldValue.map(\.id) else { return }

      for view in stack.arrangedSubviews { view.removeFromSuperview() }

      for attachment in attachments { stack.addArrangedSubview(AttachmentTile(url: attachment.url, imageData: attachment.imageData, pastedText: attachment.pastedText, side: Self.tileSize) { [unowned self] in onRemove(attachment.id) }) }
    }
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
}

/// An image fills its tile; any other file shows its Quick Look thumbnail or icon over its name, and pasted text a text icon.
/// The draft's tiles have a button that removes them; a sent prompt's, in the transcript, have none.
/// A tile for a file drags out as that file, the way a window's proxy icon does.
final class AttachmentTile: NSView, NSDraggingSource {
  private let picture = NSImageView()
  private let remove = NSButton()
  private let url: URL?
  private let imageData: Data?
  private let onRemove: (() -> Void)?

  /// `url` is nil for an image or text pasted from the clipboard.
  init(url: URL?, imageData: Data?, pastedText: String? = nil, side size: CGFloat, onRemove: (() -> Void)? = nil) {
    self.url = url
    self.imageData = imageData
    self.onRemove = onRemove
    super.init(frame: .zero)
    let iconSide = (size * 0.6).rounded()
    let well = NSView()
    well.wantsLayer = true
    well.layer?.cornerRadius = 8
    well.layer?.masksToBounds = true
    well.layer?.borderWidth = 0.5
    var title = url?.lastPathComponent ?? String(localized: .promptPastedImage)

    if pastedText != nil { title = String(localized: .promptPastedText) }

    toolTip = pastedText.map { String($0.prefix(300)) } ?? url?.lastPathComponent
    setAccessibilityElement(true)
    setAccessibilityRole(.image)
    setAccessibilityLabel(title)

    remove.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: String(localized: .promptRemoveAttachment))?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 14, weight: .regular).applying(.init(paletteColors: [.white, .black.withAlphaComponent(0.6)])))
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

  override func updateLayer() { subviews.first?.layer?.borderColor = NSColor.separatorColor.cgColor }

  override var wantsUpdateLayer: Bool { true }

  nonisolated override var mouseDownCanMoveWindow: Bool { url == nil }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { url != nil }

  /// A file's tile keeps the click so the drag that follows starts here, not as a text selection or a window move around it.
  override func mouseDown(with event: NSEvent) {
    if url == nil { super.mouseDown(with: event) }
  }

  override func mouseDragged(with event: NSEvent) {
    guard let url else { return super.mouseDragged(with: event) }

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

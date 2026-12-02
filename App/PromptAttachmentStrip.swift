import AppKit
import QuickLookThumbnailing

/// The draft's attachments as a row of tiles across the top of the prompt, each with a button that removes it.
final class PromptAttachmentStrip: NSView {
  static let tileSize = 56.0
  var onRemove: (UUID) -> Void = { _ in }
  private let stack = NSStackView()

  var attachments: [PromptAttachment] = [] {
    didSet {
      guard attachments.map(\.id) != oldValue.map(\.id) else { return }

      for view in stack.arrangedSubviews { view.removeFromSuperview() }

      for attachment in attachments { stack.addArrangedSubview(AttachmentTile(attachment) { [unowned self] in onRemove(attachment.id) }) }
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

/// An image fills its tile; any other file shows its Quick Look thumbnail or icon over its name.
private final class AttachmentTile: NSView {
  private let picture = NSImageView()
  private let remove = NSButton()
  private let onRemove: () -> Void

  init(_ attachment: PromptAttachment, onRemove: @escaping () -> Void) {
    self.onRemove = onRemove
    super.init(frame: .zero)
    let size = PromptAttachmentStrip.tileSize
    let well = NSView()
    well.wantsLayer = true
    well.layer?.cornerRadius = 8
    well.layer?.masksToBounds = true
    well.layer?.borderWidth = 0.5
    toolTip = attachment.name
    setAccessibilityElement(true)
    setAccessibilityRole(.image)
    setAccessibilityLabel(attachment.name ?? String(localized: .promptPastedImage))

    remove.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: String(localized: .promptRemoveAttachment))?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 14, weight: .regular).applying(.init(paletteColors: [.white, .black.withAlphaComponent(0.6)])))
    remove.isBordered = false
    remove.imagePosition = .imageOnly
    remove.target = self
    remove.action = #selector(pressRemove)
    remove.toolTip = String(localized: .promptRemoveAttachment)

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

    if let data = attachment.imageData {
      well.layer?.contentsGravity = .resizeAspectFill
      well.layer?.contents = NSImage(data: data)
      return
    }

    let name = NSTextField(labelWithString: attachment.name ?? "")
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
      picture.widthAnchor.constraint(equalToConstant: 32),
      picture.heightAnchor.constraint(equalToConstant: 32),
      name.leadingAnchor.constraint(equalTo: well.leadingAnchor, constant: 3),
      name.trailingAnchor.constraint(equalTo: well.trailingAnchor, constant: -3),
      name.bottomAnchor.constraint(equalTo: well.bottomAnchor, constant: -4)
    ])
    guard let url = attachment.url else { return }

    picture.image = NSWorkspace.shared.icon(forFile: url.path)
    let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 32, height: 32), scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .thumbnail)

    Task { [weak picture] in
      guard let thumbnail = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) else { return }

      picture?.image = thumbnail.nsImage
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("AttachmentTile is built in code") }

  override func updateLayer() { subviews.first?.layer?.borderColor = NSColor.separatorColor.cgColor }

  override var wantsUpdateLayer: Bool { true }

  @objc private func pressRemove() { onRemove() }
}

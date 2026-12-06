import AppKit
import UniformTypeIdentifiers

/// A conversation window's content: the transcript and the prompt field floating over its bottom edge.
/// The Gallery takes the transcript's place, and the history covers it all on the window's own background.
final class ConversationView: NSView {
  let transcript = TranscriptView()
  let gallery = GalleryView()
  let prompt = PromptField()
  let historyPage = HistoryPage()
  private let backdrop = NSBox()
  /// How far the prompt field sits above the bottom edge.
  static let promptMargin = 8.0
  private let dropFrame = NSBox()
  var showsHistory: Bool {
    get { !historyPage.isHidden }
    set {
      historyPage.isHidden = !newValue
      backdrop.isHidden = !newValue
    }
  }

  var showsGallery: Bool { !gallery.isHidden }
  /// A flight in or out is running, which a toggle waits out.
  private var isFlying = false

  init() {
    super.init(frame: .zero)
    prompt.textView.finder = transcript.textView
    gallery.isHidden = true
    gallery.onJump = { [unowned self] item in hideGallery(goingTo: item) }
    gallery.onClose = { [unowned self] in hideGallery() }
    backdrop.boxType = .custom
    backdrop.borderWidth = 0
    backdrop.fillColor = .windowBackgroundColor
    dropFrame.boxType = .custom
    dropFrame.borderWidth = 2
    dropFrame.cornerRadius = 12
    dropFrame.borderColor = .controlAccentColor
    dropFrame.isHidden = true
    showsHistory = false
    registerForDraggedTypes([.fileURL, .png, .tiff, NSPasteboard.PasteboardType(UTType.jpeg.identifier)])

    for view in [transcript, gallery, prompt, backdrop, historyPage, dropFrame] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }

    NSLayoutConstraint.activate([
      widthAnchor.constraint(greaterThanOrEqualToConstant: 500),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 220),
      transcript.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
      transcript.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.promptMargin),
      transcript.leadingAnchor.constraint(equalTo: leadingAnchor),
      transcript.trailingAnchor.constraint(equalTo: trailingAnchor),
      gallery.topAnchor.constraint(equalTo: transcript.topAnchor),
      gallery.bottomAnchor.constraint(equalTo: transcript.bottomAnchor),
      gallery.leadingAnchor.constraint(equalTo: leadingAnchor),
      gallery.trailingAnchor.constraint(equalTo: trailingAnchor),
      backdrop.topAnchor.constraint(equalTo: topAnchor),
      backdrop.bottomAnchor.constraint(equalTo: bottomAnchor),
      backdrop.leadingAnchor.constraint(equalTo: leadingAnchor),
      backdrop.trailingAnchor.constraint(equalTo: trailingAnchor),
      prompt.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
      prompt.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
      prompt.bottomAnchor.constraint(equalTo: transcript.bottomAnchor),
      historyPage.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
      historyPage.leadingAnchor.constraint(equalTo: leadingAnchor),
      historyPage.trailingAnchor.constraint(equalTo: trailingAnchor),
      historyPage.bottomAnchor.constraint(equalTo: bottomAnchor),
      dropFrame.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 4),
      dropFrame.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
      dropFrame.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
      dropFrame.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ConversationView is built in code") }

  private var takesDrops: Bool { !prompt.isHidden && !prompt.isLocked && !showsHistory }

  /// Files and images dropped anywhere in the conversation attach to the draft.
  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    let accepts = takesDrops && PromptAttachment.canRead(sender.draggingPasteboard)
    dropFrame.isHidden = !accepts
    return accepts ? .copy : []
  }

  override func draggingExited(_ sender: (any NSDraggingInfo)?) { dropFrame.isHidden = true }

  override func draggingEnded(_ sender: any NSDraggingInfo) { dropFrame.isHidden = true }

  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    let attachments = PromptAttachment.read(from: sender.draggingPasteboard, textWins: false)
    guard takesDrops, !attachments.isEmpty else { return false }

    prompt.attachments += attachments
    window?.makeFirstResponder(prompt.textView)
    return true
  }

  /// The transcript's last lines scroll clear of the field, however tall the draft makes it.
  override func layout() {
    super.layout()
    transcript.bottomInset = prompt.isHidden ? 0 : prompt.frame.height + Self.promptMargin
    gallery.bottomInset = transcript.bottomInset
  }

  // MARK: Gallery

  /// Puts the Gallery in the transcript's place. Each picture on the grid's screen flies to its icon from its thumbnail or line
  /// in the transcript, or in from the edge it is off, while the transcript fades.
  func showGallery(_ items: [GalleryItem], thumbnails: ViewerThumbnails) {
    guard !isFlying, !showsGallery else { return }

    gallery.show(items, thumbnails: thumbnails)
    gallery.isHidden = false
    gallery.collection.alphaValue = 0
    gallery.grouping.alphaValue = 0
    // The grid opens at what the transcript had on screen.
    if let first = items.first(where: { if case .above = transcript.galleryPlace(of: $0) { false } else { true } }) { gallery.reveal(first) }

    var lifted: [NSView] = []
    let flights = gallery.iconFrames().compactMap { id, frame -> GalleryFlight? in
      guard let item = items.first(where: { $0.id == id }) else { return nil }

      let icon = convert(frame, from: gallery)
      let image = gallery.icon(for: item)

      switch transcript.galleryPlace(of: item) {
      case .onScreen(let rect):
        if let thumbnail = transcript.thumbnailView(item.id) {
          thumbnail.isHidden = true
          lifted.append(thumbnail)
        }

        return GalleryFlight(image: image, from: convert(rect, from: transcript), to: icon)
      case .above: return GalleryFlight(image: image, from: icon.offsetBy(dx: 0, dy: transcript.frame.maxY - icon.minY), to: icon, fadesIn: true)
      case .below: return GalleryFlight(image: image, from: icon.offsetBy(dx: 0, dy: transcript.frame.minY - icon.maxY), to: icon, fadesIn: true)
      }
    }

    isFlying = true
    NSAnimationContext.runAnimationGroup { context in
      context.duration = 0.25
      transcript.animator().alphaValue = 0
    }

    // Top row first, left to right.
    fly(flights.sorted { $0.to.maxY > $1.to.maxY || ($0.to.maxY == $1.to.maxY && $0.to.minX < $1.to.minX) }, over: self) { [weak self] in
      guard let self else { return }

      isFlying = false

      for view in lifted { view.isHidden = false }

      guard showsGallery else { return }

      transcript.isHidden = true
      gallery.collection.alphaValue = 1
      gallery.grouping.animator().alphaValue = 1
      window?.makeFirstResponder(gallery.collection)
    }
  }

  /// Puts the transcript back, scrolled to `item` when one was opened, and flies each picture on the grid's screen back to its
  /// place there, or off the edge it is beyond.
  func hideGallery(goingTo item: GalleryItem? = nil) {
    guard !isFlying, showsGallery else { return }

    gallery.closeQuickLook()
    let icons = gallery.iconFrames().mapValues { convert($0, from: gallery) }
    transcript.alphaValue = 0
    transcript.isHidden = false
    layoutSubtreeIfNeeded()

    if let item { transcript.reveal(item) }

    // A hidden or just scrolled transcript has not laid out what is now on screen, where the pictures land.
    transcript.textView.textLayoutManager?.textViewportLayoutController.layoutViewport()

    var hidden: [NSView] = []
    let flights = gallery.items.compactMap { item -> GalleryFlight? in
      guard let icon = icons[item.id] else { return nil }

      let image = gallery.icon(for: item)

      switch transcript.galleryPlace(of: item) {
      case .onScreen(let rect):
        if let thumbnail = transcript.thumbnailView(item.id) {
          thumbnail.isHidden = true
          hidden.append(thumbnail)
        }

        return GalleryFlight(image: image, from: icon, to: convert(rect, from: transcript))
      case .above: return GalleryFlight(image: image, from: icon, to: icon.offsetBy(dx: 0, dy: transcript.frame.maxY - icon.minY), fadesOut: true)
      case .below: return GalleryFlight(image: image, from: icon, to: icon.offsetBy(dx: 0, dy: transcript.frame.minY - icon.maxY), fadesOut: true)
      }
    }

    isFlying = true
    gallery.collection.alphaValue = 0
    gallery.grouping.alphaValue = 0
    NSAnimationContext.runAnimationGroup { context in
      context.duration = 0.3
      transcript.animator().alphaValue = 1
    }

    fly(flights, over: self) { [weak self] in
      guard let self else { return }

      isFlying = false
      gallery.isHidden = true

      for view in hidden { view.isHidden = false }

      window?.makeFirstResponder(transcript.textView)
    }
  }

  /// Leaves the Gallery at once, for a conversation leaving the screen.
  func dropGallery() {
    guard showsGallery else { return }

    gallery.closeQuickLook()
    gallery.isHidden = true
    transcript.isHidden = false
    transcript.alphaValue = 1
  }
}

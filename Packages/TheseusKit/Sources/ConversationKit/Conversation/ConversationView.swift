import AppKit
import ImageIO
import TheseusCore
import TheseusUI
import UniformTypeIdentifiers

/// A conversation window's content: the transcript and the prompt field floating over its bottom edge.
/// The history covers it all on the window's own background.
package final class ConversationView: NSView {
  private enum Picture {
    case bitmap(CGImage)
    case jpeg(Data)
  }

  package let transcript = TranscriptView()
  package let prompt = PromptField()
  let historyPage = HistoryPage()
  let startScreen = StartScreen()
  private let backdrop = NSBox()
  /// How far the prompt field sits above the bottom edge.
  package static let promptMargin = 8.0
  private let dropRing = DropRing()
  /// The last visible conversation. A swipe can show it before encoding finishes or the transcript returns.
  private var picture: (content: Picture, size: NSSize)?
  private var pictureEncoding: Task<Void, Never>?
  private let pictureBox = NSBox()
  private let pictureView = NSImageView()
  var showsHistory: Bool {
    get { !historyPage.isHidden }
    set {
      historyPage.isHidden = !newValue
      backdrop.isHidden = !newValue
    }
  }

  init() {
    super.init(frame: .zero)
    prompt.editor.findTarget = transcript.textView
    prompt.onTabOut = { [unowned self] in transcript.cards.focusQuestion() }
    transcript.cards.onLeaveCard = { [unowned self] in window?.makeFirstResponder(prompt.textView) }
    backdrop.boxType = .custom
    backdrop.borderWidth = 0
    backdrop.fillColor = .windowBackgroundColor
    dropRing.isHidden = true
    pictureBox.boxType = .custom
    pictureBox.borderWidth = 0
    pictureBox.fillColor = .windowBackgroundColor
    pictureBox.contentViewMargins = .zero
    pictureBox.contentView = pictureView
    pictureBox.isHidden = true
    pictureView.imageScaling = .scaleNone
    pictureView.imageAlignment = .alignTopLeft
    showsHistory = false
    registerForDraggedTypes([.fileURL, .png, .tiff, NSPasteboard.PasteboardType(UTType.jpeg.identifier)])

    for view in [transcript, startScreen, prompt, backdrop, historyPage, dropRing, pictureBox] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }

    NSLayoutConstraint.activate([
      heightAnchor.constraint(greaterThanOrEqualToConstant: 220),
      transcript.topAnchor.constraint(equalTo: topAnchor),
      transcript.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.promptMargin),
      transcript.leadingAnchor.constraint(equalTo: leadingAnchor),
      transcript.trailingAnchor.constraint(equalTo: trailingAnchor),
      backdrop.topAnchor.constraint(equalTo: topAnchor),
      backdrop.bottomAnchor.constraint(equalTo: bottomAnchor),
      backdrop.leadingAnchor.constraint(equalTo: leadingAnchor),
      backdrop.trailingAnchor.constraint(equalTo: trailingAnchor),
      prompt.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
      prompt.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
      prompt.bottomAnchor.constraint(equalTo: transcript.bottomAnchor),
      startScreen.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
      startScreen.leadingAnchor.constraint(equalTo: leadingAnchor),
      startScreen.trailingAnchor.constraint(equalTo: trailingAnchor),
      startScreen.bottomAnchor.constraint(equalTo: prompt.topAnchor),
      historyPage.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
      historyPage.leadingAnchor.constraint(equalTo: leadingAnchor),
      historyPage.trailingAnchor.constraint(equalTo: trailingAnchor),
      historyPage.bottomAnchor.constraint(equalTo: bottomAnchor),
      dropRing.topAnchor.constraint(equalTo: prompt.topAnchor, constant: -DropRing.outset),
      dropRing.leadingAnchor.constraint(equalTo: prompt.leadingAnchor, constant: -DropRing.outset),
      dropRing.trailingAnchor.constraint(equalTo: prompt.trailingAnchor, constant: DropRing.outset),
      dropRing.bottomAnchor.constraint(equalTo: prompt.bottomAnchor, constant: DropRing.outset),
      pictureBox.topAnchor.constraint(equalTo: topAnchor),
      pictureBox.bottomAnchor.constraint(equalTo: bottomAnchor),
      pictureBox.leadingAnchor.constraint(equalTo: leadingAnchor),
      pictureBox.trailingAnchor.constraint(equalTo: trailingAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ConversationView is built in code") }

  /// Keeps a picture of the conversation as it shows now.
  package func takePicture() {
    guard window != nil, !bounds.isEmpty, let bitmap = bitmapImageRepForCachingDisplay(in: bounds) else { return }

    cacheDisplay(in: bounds, to: bitmap)
    guard let image = bitmap.cgImage else { return }

    let size = bounds.size
    var fill = NSColor.white.cgColor
    effectiveAppearance.performAsCurrentDrawingAppearance {
      fill = (NSColor.windowBackgroundColor.usingColorSpace(.sRGB) ?? .white).cgColor
    }
    picture = (.bitmap(image), size)
    pictureEncoding?.cancel()
    pictureEncoding = Task { [weak self, fill] in
      guard let data = await Self.encodePicture(image, fill: fill), !Task.isCancelled else { return }

      self?.picture = (.jpeg(data), size)
    }
  }

  @concurrent
  private static func encodePicture(_ image: CGImage, fill: CGColor) async -> Data? {
    guard !Task.isCancelled else { return nil }

    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }

    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9, kCGImageDestinationBackgroundColor: fill] as CFDictionary)
    return CGImageDestinationFinalize(destination) ? data as Data : nil
  }

  /// Puts the kept picture over the conversation, at the size it was taken, until `hidePicture()`.
  package func showPicture() {
    guard let picture else { return }

    let image: NSImage

    switch picture.content {
    case .bitmap(let bitmap): image = NSImage(cgImage: bitmap, size: picture.size)
    case .jpeg(let data):
      guard let decoded = NSImage(data: data) else { return }

      decoded.size = picture.size
      image = decoded
    }

    pictureView.image = image
    pictureBox.isHidden = false
  }

  package func hidePicture() {
    pictureBox.isHidden = true
    pictureView.image = nil
  }

  private var takesDrops: Bool { !prompt.isHidden && !prompt.isLocked && !showsHistory }

  /// Files and images dropped anywhere in the conversation attach to the draft.
  package override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    let accepts = takesDrops && PromptAttachment.canRead(sender.draggingPasteboard)
    dropRing.isHidden = !accepts
    return accepts ? .copy : []
  }

  package override func draggingExited(_ sender: (any NSDraggingInfo)?) { dropRing.isHidden = true }

  package override func draggingEnded(_ sender: any NSDraggingInfo) { dropRing.isHidden = true }

  package override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    guard takesDrops, prompt.attach(from: sender.draggingPasteboard, textWins: false) else { return false }

    window?.makeFirstResponder(prompt.textView)
    return true
  }

  /// The transcript's last lines scroll clear of the field, however tall the draft makes it.
  package override func layout() {
    super.layout()
    transcript.bottomInset = prompt.isHidden ? 0 : prompt.frame.height + Self.promptMargin
  }
}

/// The system focus ring around the prompt field while a drop would attach to the draft. The view reaches past the field so the ring,
/// which draws outside its shape, is not clipped.
private final class DropRing: NSView {
  static let outset = 4.0

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func draw(_ dirtyRect: NSRect) {
    NSFocusRingPlacement.only.set()
    NSBezierPath(roundedRect: bounds.insetBy(dx: Self.outset, dy: Self.outset), xRadius: PromptField.cornerRadius, yRadius: PromptField.cornerRadius).fill()
  }
}

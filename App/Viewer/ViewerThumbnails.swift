import AppKit
import QuickLookThumbnailing

/// The pictures of a Viewer's items: a page's latest snapshot, or the picture its `preview_start` call returned until the page has
/// loaded here; a file's Quick Look thumbnail.
@MainActor
final class ViewerThumbnails {
  /// Runs when a picture arrives.
  var onChange: () -> Void = {}
  /// Grows with every picture that arrives, so a view can tell whether to draw again.
  private(set) var version = 0
  private var snapshots: [String: NSImage] = [:]
  private var pictures: [String: (source: String, image: NSImage)] = [:]
  private var files: [String: NSImage] = [:]
  private var requested: Set<String> = []

  /// The picture as an icon `width` wide for the strip and the grid: a file's thumbnail as Quick Look made it, or a card with the
  /// top of a page, or with a symbol while there is no picture.
  func icon(for item: ViewerItem, width: Double) -> NSImage {
    let image = image(for: item)

    if item.kind == .file, let image { return image }

    return NSImage(size: NSSize(width: width, height: (width * 0.75).rounded()), flipped: true) { rect in
      let outline = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)

      NSGraphicsContext.saveGraphicsState()
      outline.addClip()
      NSColor.textBackgroundColor.setFill()
      rect.fill()

      if let image, image.size.width > 0, image.size.height > 0 {
        let scale = max(rect.width / image.size.width, rect.height / image.size.height)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)

        image.draw(in: NSRect(x: (rect.width - size.width) / 2, y: 0, width: size.width, height: size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
      } else if let symbol = NSImage(systemSymbolName: item.kind == .page ? "globe" : "doc", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: rect.height * 0.4, weight: .regular).applying(.init(paletteColors: [.tertiaryLabelColor]))) {
        symbol.draw(in: NSRect(x: (rect.width - symbol.size.width) / 2, y: (rect.height - symbol.size.height) / 2, width: symbol.size.width, height: symbol.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
      }

      NSGraphicsContext.restoreGraphicsState()
      NSColor.separatorColor.setStroke()
      outline.stroke()
      return true
    }
  }

  /// Nil while there is none, which draws as a symbol.
  func image(for item: ViewerItem) -> NSImage? {
    if item.kind == .file { return fileImage(item.address) }

    if let snapshot = snapshots[item.id] { return snapshot }

    guard let picture = item.picture else { return nil }

    if let decoded = pictures[item.id], decoded.source == picture.id { return decoded.image }

    guard let image = NSImage(data: picture.data) else { return nil }

    pictures[item.id] = (picture.id, image)
    return image
  }

  func setSnapshot(_ image: NSImage, for id: String) {
    snapshots[id] = image
    changed()
  }

  /// A file changed on disk, so its thumbnail is made again.
  func forget(_ path: String) {
    guard requested.remove(path) != nil else { return }

    changed()
  }

  private func changed() {
    version += 1
    onChange()
  }

  /// Quick Look answers with the file's icon first and its thumbnail after. A file that is gone gets neither.
  private func fileImage(_ path: String) -> NSImage? {
    if requested.insert(path).inserted { Self.generate(path, for: self) }

    return files[path]
  }

  /// Quick Look calls back on a queue of its own, so the handler is made off the main actor and hops to it.
  private nonisolated static func generate(_ path: String, for thumbnails: ViewerThumbnails) {
    let request = QLThumbnailGenerator.Request(fileAt: URL(filePath: path), size: CGSize(width: 320, height: 240), scale: 2, representationTypes: .all)

    QLThumbnailGenerator.shared.generateRepresentations(for: request) { [weak thumbnails] representation, _, _ in
      guard let image = representation?.nsImage else { return }

      Task { @MainActor in
        thumbnails?.files[path] = image
        thumbnails?.changed()
      }
    }
  }
}

/// An item's picture: the top of a page, filling the frame, or a file's thumbnail fitted inside it. A symbol stands in until there is one.
final class ViewerThumbnailView: NSView {
  var image: NSImage? { didSet { needsDisplay = true } }
  var kind = ViewerItem.Kind.page { didSet { needsDisplay = true } }
  /// Rounds the corners of a page's picture, for a thumbnail; the picture of a cold page fills the content square.
  var cornerRadius = 4.0

  override var isFlipped: Bool { true }

  override func draw(_ dirtyRect: NSRect) {
    guard let image, image.size.width > 0, image.size.height > 0, bounds.width > 0, bounds.height > 0 else { return drawSymbol() }

    guard kind == .page else {
      let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
      let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)

      return image.draw(in: NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    let frame = bounds.insetBy(dx: 0.5, dy: 0.5)
    let outline = NSBezierPath(roundedRect: frame, xRadius: cornerRadius, yRadius: cornerRadius)
    let scale = max(bounds.width / image.size.width, bounds.height / image.size.height)
    let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)

    NSGraphicsContext.saveGraphicsState()
    outline.addClip()
    NSColor.textBackgroundColor.setFill()
    bounds.fill()
    image.draw(in: NSRect(x: (bounds.width - size.width) / 2, y: 0, width: size.width, height: size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    NSGraphicsContext.restoreGraphicsState()

    guard cornerRadius > 0 else { return }

    NSColor.separatorColor.setStroke()
    outline.stroke()
  }

  private func drawSymbol() {
    let configuration = NSImage.SymbolConfiguration(pointSize: max(12, min(bounds.width, bounds.height) * 0.4), weight: .regular).applying(.init(paletteColors: [.tertiaryLabelColor]))
    guard let symbol = NSImage(systemSymbolName: kind == .page ? "globe" : "doc", accessibilityDescription: nil)?.withSymbolConfiguration(configuration) else { return }

    symbol.draw(in: NSRect(x: (bounds.width - symbol.size.width) / 2, y: (bounds.height - symbol.size.height) / 2, width: symbol.size.width, height: symbol.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
  }
}

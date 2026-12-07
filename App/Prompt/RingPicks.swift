import AppKit

/// What the prompt's ring draws: the model's initial, and how many of the effort levels the model takes are in force.
struct RingPicks: Equatable {
  var initial: String
  var levels: Int
  var filled: Int

  static let diameter = 20.0

  /// The initial in a ring cut into one segment per effort level, starting at twelve o'clock, or in a plain ring for a model
  /// without levels. A template, so the button's tint colors it and the levels not in force draw fainter.
  var image: NSImage {
    let image = NSImage(size: NSSize(width: Self.diameter, height: Self.diameter), flipped: false) { [self] rect in
      let stroke = Self.diameter / 10
      let center = NSPoint(x: rect.midX, y: rect.midY)
      let radius = (Self.diameter - stroke) / 2
      let gap = 18.0

      if levels == 0 {
        let ring = NSBezierPath(ovalIn: rect.insetBy(dx: stroke / 2, dy: stroke / 2))
        ring.lineWidth = stroke * 0.75
        NSColor.black.setStroke()
        ring.stroke()
      }

      for index in 0..<levels {
        let segment = NSBezierPath()
        let start = 90 - 360 * Double(index) / Double(levels) - gap / 2
        let end = 90 - 360 * Double(index + 1) / Double(levels) + gap / 2
        segment.appendArc(withCenter: center, radius: radius, startAngle: start, endAngle: end, clockwise: true)
        segment.lineWidth = stroke
        NSColor.black.withAlphaComponent(index < filled ? 1 : 0.25).setStroke()
        segment.stroke()
      }

      let rounded = NSFont.systemFont(ofSize: Self.diameter / 2, weight: .bold)
      let font = rounded.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 0) } ?? rounded
      let letter = NSAttributedString(string: initial, attributes: [.font: font, .foregroundColor: NSColor.black])
      let size = letter.size()
      // Centered on its capital's height, which is where a letter in a circle looks centered.
      letter.draw(at: NSPoint(x: center.x - size.width / 2, y: center.y - font.capHeight / 2 + font.descender))
      return true
    }

    image.isTemplate = true
    return image
  }
}

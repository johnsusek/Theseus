import AppKit

/// How full the context is as half a pie chart: a half disc with a wedge swept from its left edge, green until the meter's level
/// turns it orange and then red. Drawn when shown, so the colors follow the appearance.
@MainActor
package func contextGauge(_ meter: ContextMeter, side: CGFloat, label: String) -> NSImage {
  let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
    let radius = side / 2 - 4
    let center = NSPoint(x: rect.midX, y: rect.midY - radius / 2)
    let wedge = { (end: Double) in
      let path = NSBezierPath()
      path.move(to: center)
      path.appendArc(withCenter: center, radius: radius, startAngle: 180, endAngle: end, clockwise: true)
      path.close()
      return path
    }

    NSColor.tertiaryLabelColor.setFill()
    wedge(0).fill()

    guard meter.fraction > 0 else { return true }

    (meter.level == .normal ? NSColor.systemGreen : meter.level.color).setFill()
    wedge(180 - 180 * meter.fraction).fill()
    return true
  }

  image.accessibilityDescription = label
  return image
}

import AppKit
import ClaudeEngine

/// A ring over a faint track, filled clockwise from the top to `fraction`. Drawn when shown, so the colors follow the appearance.
@MainActor
func usageRing(_ fraction: Double, color: NSColor, label: String) -> NSImage {
  let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
    let width = 2.5
    let circle = rect.insetBy(dx: 1 + width / 2, dy: 1 + width / 2)
    let track = NSBezierPath(ovalIn: circle)
    track.lineWidth = width
    NSColor.tertiaryLabelColor.setStroke()
    track.stroke()

    guard fraction > 0 else { return true }

    let arc = NSBezierPath()
    arc.appendArc(withCenter: NSPoint(x: circle.midX, y: circle.midY), radius: circle.width / 2, startAngle: 90, endAngle: 90 - 360 * fraction, clockwise: true)
    arc.lineWidth = width
    arc.lineCapStyle = .round
    color.setStroke()
    arc.stroke()
    return true
  }

  image.accessibilityDescription = label
  return image
}

/// The plan limits in one image: the weekly limit as a ring and the 5-hour limit as a half-tone pie inside it, each in its own limit's
/// color, and a model-scoped weekly limit as a label-colored dot on the ring; a red disc once a limit is used up. Drawn when shown, so
/// the colors follow the appearance.
@MainActor
func planGauge(_ meter: PlanMeter, label: String) -> NSImage {
  let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
    if meter.isFull {
      NSColor.systemRed.setFill()
      NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
      return true
    }

    let center = NSPoint(x: rect.midX, y: rect.midY)
    let radius = 6.75
    let width = 2.5
    let fraction = { (limit: PlanUsage.Limit?) in min(max((limit?.percent ?? 0) / 100, 0), 1) }
    let color = { (limit: PlanUsage.Limit) in MeterRow.Level(severity: limit.severity).color }

    if let session = meter.session, fraction(session) > 0 {
      let pie = NSBezierPath()
      pie.move(to: center)
      pie.appendArc(withCenter: center, radius: 5.6, startAngle: 90, endAngle: 90 - 360 * fraction(session), clockwise: true)
      pie.close()
      color(session).withAlphaComponent(0.5).setFill()
      pie.fill()
    }

    let track = NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    track.lineWidth = width
    NSColor.tertiaryLabelColor.setStroke()
    track.stroke()

    if let weekly = meter.weekly, fraction(weekly) > 0 {
      let arc = NSBezierPath()
      arc.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: 90 - 360 * fraction(weekly), clockwise: true)
      arc.lineWidth = width
      arc.lineCapStyle = .butt
      color(weekly).setStroke()
      arc.stroke()
    }

    guard let scoped = meter.scoped, fraction(scoped) > 0 else { return true }

    let angle = (90 - 360 * fraction(scoped)) * .pi / 180
    let dot = NSPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
    let disc = { (size: Double) in NSBezierPath(ovalIn: NSRect(x: dot.x - size, y: dot.y - size, width: size * 2, height: size * 2)) }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current?.compositingOperation = .clear
    disc(2.4).fill()
    NSGraphicsContext.restoreGraphicsState()
    NSColor.labelColor.setFill()
    disc(1.6).fill()
    return true
  }

  image.accessibilityDescription = label
  return image
}

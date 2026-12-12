import AppKit
import ClaudeEngine

/// A ring over a faint track, filled clockwise from the top to `fraction`. Drawn when shown, so the colors follow the appearance.
@MainActor
func usageRing(_ fraction: Double, color: NSColor, label: String) -> NSImage {
  let side = PromptCircleButton.diameter
  let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
    let width = 3.5
    let circle = rect.insetBy(dx: 2 + width / 2, dy: 2 + width / 2)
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
/// color; a red disc once a limit is used up. In a session whose model has a weekly limit of its own, such as Weekly Fable, the ring
/// shows whichever weekly limit is fuller. With threshold colors off, every limit takes the normal color. Drawn when shown, so the colors follow the appearance.
@MainActor
func planGauge(_ meter: PlanMeter, label: String, colored: Bool) -> NSImage {
  let side = PromptCircleButton.diameter
  let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
    if meter.isFull {
      (colored ? NSColor.systemRed : MeterRow.Level.normal.color).setFill()
      NSBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2)).fill()
      return true
    }

    let center = NSPoint(x: rect.midX, y: rect.midY)
    let width = 3.5
    let radius = side / 2 - 2 - width / 2
    let fraction = { (limit: PlanUsage.Limit?) in min(max((limit?.percent ?? 0) / 100, 0), 1) }
    let color = { (limit: PlanUsage.Limit) in (colored ? MeterRow.Level(severity: limit.severity) : .normal).color }

    if let session = meter.session, fraction(session) > 0 {
      let pie = NSBezierPath()
      pie.move(to: center)
      pie.appendArc(withCenter: center, radius: radius - width / 2 - 1, startAngle: 90, endAngle: 90 - 360 * fraction(session), clockwise: true)
      pie.close()
      color(session).withAlphaComponent(0.5).setFill()
      pie.fill()
    }

    let track = NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    track.lineWidth = width
    NSColor.tertiaryLabelColor.setStroke()
    track.stroke()

    if let weekly = [meter.weekly, meter.scoped].compactMap({ $0 }).max(by: { fraction($0) < fraction($1) }), fraction(weekly) > 0 {
      let arc = NSBezierPath()
      arc.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: 90 - 360 * fraction(weekly), clockwise: true)
      arc.lineWidth = width
      arc.lineCapStyle = .butt
      color(weekly).setStroke()
      arc.stroke()
    }

    return true
  }

  image.accessibilityDescription = label
  return image
}

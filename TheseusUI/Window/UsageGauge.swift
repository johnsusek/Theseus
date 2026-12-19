import AppKit
import ClaudeEngine

/// The plan limits in one image: the weekly limit as a ring and the 5-hour limit as a half-tone pie inside it, each in its own limit's
/// color; a red disc once a limit is used up, unless usage credits are paying, which draws a dashed ring of the credits left with
/// their count in the center and no pie (the 5-hour limit stops counting then). Past 90% the fullest limit's percent takes the pie's place. In a session whose model has a weekly limit of its own, such as Weekly Fable, the ring
/// shows whichever weekly limit is fuller. With threshold colors off, every limit takes the normal color. Drawn when shown, so the colors follow the appearance.
@MainActor
package func planGauge(_ meter: PlanMeter, side: CGFloat, label: String, colored: Bool) -> NSImage {
  let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
    let center = NSPoint(x: rect.midX, y: rect.midY)
    let fraction = { (limit: PlanUsage.Limit?) in min(max((limit?.percent ?? 0) / 100, 0), 1) }
    let color = { (limit: PlanUsage.Limit) in (colored ? MeterRow.Level(severity: limit.severity) : .normal).color }
    let fullest = meter.limits.max { $0.percent < $1.percent }.flatMap { $0.percent > 90 ? $0 : nil }
    let width = 2.0
    let radius = side / 2 - 4 - width / 2

    // Credits paying: a dashed ring of the share of the cap left, counting down, with the credits left in its center.
    if meter.isOnCredits, let credits = meter.credits {
      let level = colored ? MeterRow.Level(severity: credits.severity) : .normal
      let left = credits.cap.map { $0 > 0 ? (credits.remaining ?? 0) / $0 : 0 } ?? 1
      let track = NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
      let dash: [CGFloat] = [2, 1.5]
      track.lineWidth = width
      track.setLineDash(dash, count: dash.count, phase: 0)
      NSColor.tertiaryLabelColor.setStroke()
      track.stroke()

      if left > 0 {
        let arc = NSBezierPath()
        arc.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: 90 - 360 * left, clockwise: true)
        arc.lineWidth = width
        arc.setLineDash(dash, count: dash.count, phase: 0)
        level.color.setStroke()
        arc.stroke()
      }

      guard let remaining = credits.remaining else { return true }

      let text = remaining >= 1000 ? "\(Int(remaining / 1000))k" : "\(Int(remaining))"
      let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 9, weight: .regular, width: .compressed), .foregroundColor: level.color]
      let size = text.size(withAttributes: attributes)
      text.draw(at: NSPoint(x: center.x - size.width / 2, y: center.y - size.height / 2), withAttributes: attributes)
      return true
    }

    if meter.isFull {
      (colored ? NSColor.systemRed : MeterRow.Level.normal.color).setFill()
      NSBezierPath(ovalIn: rect.insetBy(dx: 4, dy: 4)).fill()
      return true
    }

    if let fullest {
      let text = "\(Int(fullest.percent.rounded()))"
      let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 9, weight: .regular, width: .compressed), .foregroundColor: color(fullest)]
      let size = text.size(withAttributes: attributes)
      text.draw(at: NSPoint(x: center.x - size.width / 2, y: center.y - size.height / 2), withAttributes: attributes)
    } else if let session = meter.session, fraction(session) > 0 {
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

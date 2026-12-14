import AppKit
import TheseusCore

/// One launch.json configuration or tasks.json task as the Run sidebar shows it.
struct ServerListRow: Equatable, Identifiable {
  enum State { case stopped, starting, running, failed, done }

  var job: PreviewServers.JobID
  var address: String?
  var state: State
  /// How a failed server ended, or how long a finished task took.
  var ending: String?
  /// Whether it has run, so the bottom panel has its log.
  var hasLog: Bool
  var name: String { job.name }
  var isTask: Bool { job.isTask }
  var id: String { (isTask ? "task/" : "server/") + name }
  var isRunning: Bool { state == .running || state == .starting }

  /// The status symbol, its spoken label and its color.
  var mark: (symbol: String, label: String, color: NSColor) {
    switch state {
    case .running: ("circle.fill", String(localized: .statusRunning), .systemGreen)
    case .starting: ("circle.dotted", String(localized: .serverStarting), .systemOrange)
    case .failed: ("exclamationmark.triangle.fill", String(localized: .serverFailed), .systemRed)
    case .stopped: ("circle", String(localized: .serverStopped), .tertiaryLabelColor)
    case .done: ("checkmark.circle", String(localized: .serverDone), .secondaryLabelColor)
    }
  }

  @MainActor
  init(_ entry: WindowServers.Entry) {
    let run = entry.run
    job = entry.id
    address = entry.address?.replacing(/^[a-z]+:\/\//, with: "")
    hasLog = run != nil
    state = .stopped

    if let run {
      if run.isRunning { state = run.isReady ? .running : .starting }
      if run.failed { state = .failed }
      if run.succeeded { state = .done }
    }

    ending = state == .failed || state == .done ? run?.menuStatus(now: .now) : nil
  }
}

/// A toolbar image of how many servers run: a green dot and the count, a hollow gray dot alone when none run, or a red warning in
/// place of the dot while a failure is unseen. Drawn when shown, so its colors follow the appearance.
@MainActor
func serverCountImage(_ activity: ServerActivity, label: String) -> NSImage {
  let count = (activity.runningCount > 0 ? "\(activity.runningCount)" : "") as NSString
  let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
  let textSize = count.size(withAttributes: [.font: font])
  let markWidth = activity.needsAttention ? 15.0 : 8.0
  let size = NSSize(width: ceil(markWidth + (count.length > 0 ? 4 + textSize.width : 0)), height: 18)

  let image = NSImage(size: size, flipped: false) { rect in
    let mark = NSRect(x: 0, y: (rect.height - markWidth) / 2, width: markWidth, height: markWidth)

    if activity.needsAttention {
      let warning = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)?.withSymbolConfiguration(.init(paletteColors: [.systemRed]))
      warning?.draw(in: mark)
    } else if activity.runningCount > 0 {
      NSColor.systemGreen.setFill()
      NSBezierPath(ovalIn: mark).fill()
    } else {
      let ring = NSBezierPath(ovalIn: mark.insetBy(dx: 0.75, dy: 0.75))
      ring.lineWidth = 1.5
      NSColor.tertiaryLabelColor.setStroke()
      ring.stroke()
    }

    count.draw(at: NSPoint(x: markWidth + 4, y: (rect.height - textSize.height) / 2), withAttributes: [.font: font, .foregroundColor: NSColor.labelColor])
    return true
  }

  image.accessibilityDescription = label
  return image
}

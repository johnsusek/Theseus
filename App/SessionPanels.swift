import AppKit

/// Which right-side panels each session had open, kept across launches. A session with nothing saved, such as a new one, opens them as
/// they were last set in any session.
enum SessionPanels {
  enum Panel: String {
    case viewer = "ViewerShown"
    case files = "ShowsFiles"
  }

  private static let key = "SessionPanels"

  static func isShown(_ panel: Panel, session id: String?) -> Bool {
    let saved = id.flatMap { (UserDefaults.standard.dictionary(forKey: key)?[$0] as? [String: Bool])?[panel.rawValue] }
    return saved ?? UserDefaults.standard.bool(forKey: panel.rawValue)
  }

  static func set(_ panel: Panel, shown: Bool, session id: String?) {
    UserDefaults.standard.set(shown, forKey: panel.rawValue)
    guard let id else { return }

    var all = UserDefaults.standard.dictionary(forKey: key) ?? [:]
    var panels = all[id] as? [String: Bool] ?? [:]
    panels[panel.rawValue] = shown
    all[id] = panels
    UserDefaults.standard.set(all, forKey: key)
  }
}

extension NSWindow {
  /// Widens the window by `delta` to its right, or narrows it for a negative one, as far as its screen allows and staying on it. A right
  /// panel that opens or closes this way leaves the conversation and the session sidebar their widths.
  func widen(by delta: Double) {
    guard let visible = (screen ?? NSScreen.main)?.visibleFrame else { return }

    var frame = frame
    frame.size.width = min(frame.width + delta, visible.width)
    frame.origin.x = max(visible.minX, min(frame.origin.x, visible.maxX - frame.width))
    setFrame(frame, display: true)
  }
}

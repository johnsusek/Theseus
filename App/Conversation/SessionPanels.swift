import AppKit

/// Whether each session had its Viewer open, kept across launches. A new session opens with it closed; what it shows before its
/// process has started is held in memory and saved once the session has an id.
@MainActor enum SessionPanels {
  private static let viewerKey = "ViewerShown"
  private static let key = "SessionPanels"
  private static var unsaved: [String: Any] = [:]

  private static func values(session id: String?) -> [String: Any] {
    guard let id else { return unsaved }

    return UserDefaults.standard.dictionary(forKey: key)?[id] as? [String: Any] ?? [:]
  }

  private static func store(_ value: Any, for name: String, session id: String?) {
    guard let id else {
      unsaved[name] = value
      return
    }

    var all = UserDefaults.standard.dictionary(forKey: key) ?? [:]
    var values = all[id] as? [String: Any] ?? [:]
    values[name] = value
    all[id] = values
    UserDefaults.standard.set(all, forKey: key)
  }

  static func showsViewer(session id: String?) -> Bool { values(session: id)[viewerKey] as? Bool ?? false }

  static func setShowsViewer(_ shown: Bool, session id: String?) { store(shown, for: viewerKey, session: id) }

  /// Forgets what a session that has not started showed, for a new one starting.
  static func clearUnsaved() { unsaved = [:] }

  /// Saves what a new session showed before it had an id.
  static func adopt(session id: String) {
    for (name, value) in unsaved { store(value, for: name, session: id) }

    unsaved = [:]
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

import Foundation

/// Whether each session had its Viewer open, kept across launches. What a new session shows before its
/// process has started is held in memory and saved once the session has an id.
@MainActor public enum SessionPanels {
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

  public static func showsViewer(session id: String?) -> Bool { values(session: id)[viewerKey] as? Bool ?? false }

  public static func setShowsViewer(_ shown: Bool, session id: String?) { store(shown, for: viewerKey, session: id) }

  /// Forgets what a session that has not started showed, for a new one starting.
  public static func clearUnsaved() { unsaved = [:] }

  /// Saves what a new session showed before it had an id.
  public static func adopt(session id: String) {
    for (name, value) in unsaved { store(value, for: name, session: id) }

    unsaved = [:]
  }
}

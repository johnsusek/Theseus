import Observation
import TheseusStorage

/// App-wide settings kept in UserDefaults, which menus and the Settings window change.
@MainActor @Observable
public final class GeneralSettings {
  public static let shared = GeneralSettings()

  /// Each suggestion is one more model request, so it starts off. Applies from a conversation's next start or resume.
  public var promptSuggestions = AppSettings.shared.read(.promptSuggestions) ?? false {
    didSet { AppSettings.shared.write(promptSuggestions, .promptSuggestions) }
  }

  /// The sidebar's lists show in windows of their own, not in each project window.
  public var sidebarDetached = AppSettings.shared.read(.sidebarDetached) ?? true {
    didSet { AppSettings.shared.write(sidebarDetached, .sidebarDetached) }
  }

  /// The Viewer shows in a window of its own, not in each project window.
  public var viewerDetached = AppSettings.shared.read(.viewerDetached) ?? true {
    didSet { AppSettings.shared.write(viewerDetached, .viewerDetached) }
  }

  /// Off until asked for, since turning it on brings up the system's request for motion access.
  public var headGestures = AppSettings.shared.read(.headGestures) ?? false {
    didSet { AppSettings.shared.write(headGestures, .headGestures) }
  }
}

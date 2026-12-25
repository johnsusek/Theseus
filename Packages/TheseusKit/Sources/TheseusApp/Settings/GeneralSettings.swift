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

  /// Off until asked for, since turning it on brings up the system's request for motion access.
  public var headGestures = AppSettings.shared.read(.headGestures) ?? false {
    didSet { AppSettings.shared.write(headGestures, .headGestures) }
  }
}

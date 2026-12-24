import Observation
import TheseusStorage

/// App-wide settings kept in UserDefaults, which menus change.
@MainActor @Observable
public final class GeneralSettings {
  public static let shared = GeneralSettings()

  /// Each suggestion is one more model request, so it starts off. Applies from a conversation's next start or resume.
  public var promptSuggestions = AppSettings.shared.read(.promptSuggestions) ?? false {
    didSet { AppSettings.shared.write(promptSuggestions, .promptSuggestions) }
  }
}

import ClaudeEngine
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

  /// The prompt row's controls hidden from its context menu, by `PromptBar` key.
  var promptHiddenControls = Set(AppSettings.shared.read(.promptHiddenControls) as [String]? ?? []) {
    didSet { AppSettings.shared.write(promptHiddenControls.sorted(), .promptHiddenControls) }
  }

  /// Every launch turns on the task tools and leaves thinking text out as the desktop app does.
  static func configureLaunch(_ options: inout SessionOptions) {
    options.enableTaskTools = true
    options.thinkingDisplay = .omitted
  }
}

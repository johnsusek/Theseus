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

  /// Colors the plan usage gauge orange and red as limits near their end. The gauge's context menu changes it.
  var usageThresholdColors = AppSettings.shared.read(.usageThresholdColors) ?? true {
    didSet { AppSettings.shared.write(usageThresholdColors, .usageThresholdColors) }
  }

  /// Every launch turns on the task tools, leaves thinking text out as the desktop app does, and lets the mode menu offer Bypass.
  static func configureLaunch(_ options: inout SessionOptions) {
    options.enableTaskTools = true
    options.thinkingDisplay = .omitted
    options.extraArguments.append("--allow-dangerously-skip-permissions")
  }
}

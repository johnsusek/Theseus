import ClaudeEngine

extension SessionOptions {
  /// Every launch turns on the task tools and leaves thinking text out as the desktop app does.
  public static func configureLaunch(_ options: inout SessionOptions) {
    options.enableTaskTools = true
    options.thinkingDisplay = .omitted
  }
}

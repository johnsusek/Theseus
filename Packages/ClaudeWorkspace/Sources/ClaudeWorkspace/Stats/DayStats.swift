import Foundation

/// One local day's counters from one transcript, or from many once merged.
struct DayStats: Codable, Sendable, Equatable {
  /// Each turn's working time, credited to the day the turn opened.
  var turnSeconds: [Double] = []
  var inputTokens = 0
  var cacheReadTokens = 0
  var cacheWriteTokens = 0
  var toolResults = 0
  var toolErrors = 0
  /// Tool results the user approved or rejected in a permission prompt.
  var permissionPrompts = 0
  /// Those prompts by command: the tool's name, or for Bash the command's first two words.
  var askedCommands: [String: Int] = [:]

  mutating func add(_ other: DayStats) {
    turnSeconds += other.turnSeconds
    inputTokens += other.inputTokens
    cacheReadTokens += other.cacheReadTokens
    cacheWriteTokens += other.cacheWriteTokens
    toolResults += other.toolResults
    toolErrors += other.toolErrors
    permissionPrompts += other.permissionPrompts
    askedCommands.merge(other.askedCommands, uniquingKeysWith: +)
  }

  /// A day's key, `yyyy-MM-dd` in `calendar`'s time zone.
  static func key(_ date: Date, calendar: Calendar) -> String {
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
  }
}

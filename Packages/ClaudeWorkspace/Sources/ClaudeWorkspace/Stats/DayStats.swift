import Foundation

/// One local day's counters from one transcript, or from many once merged.
struct DayStats: Codable, Sendable, Equatable {
  struct Tokens: Codable, Sendable, Equatable {
    var replies = 0
    var input = 0
    var output = 0
    var cacheRead = 0
    var cacheWrite = 0
    var thinking = 0

    mutating func add(_ other: Tokens) {
      replies += other.replies
      input += other.input
      output += other.output
      cacheRead += other.cacheRead
      cacheWrite += other.cacheWrite
      thinking += other.thinking
    }
  }

  struct ToolCounts: Codable, Sendable, Equatable {
    var calls = 0
    var failures = 0
    var asked = 0
  }

  var turns = 0
  var prompts = 0
  /// Main transcripts whose first row falls on the day, by the app that started them.
  var sessions: [String: Int] = [:]
  /// Gaps inside turns, credited to the day and hour each gap starts in.
  var workingSeconds: Double = 0
  var hours = [Double](repeating: 0, count: 24)
  /// Each turn's working time, credited to the day the turn opened.
  var turnSeconds: [Double] = []
  /// The longest turn with no gap skipped or capped.
  var longestRunSeconds: Double = 0
  var linesAdded = 0
  var linesRemoved = 0
  var files: Set<String> = []
  var commits = 0
  var pushes = 0
  var pullRequests = 0
  var compactions = 0
  var apiErrors = 0
  var interruptions = 0
  var rejections = 0
  /// Token counts by model id.
  var tokens: [String: Tokens] = [:]
  /// Replies by effort level.
  var efforts: [String: Int] = [:]
  var fastReplies = 0
  /// Replies that record a speed, the denominator of the fast-mode share.
  var timedReplies = 0
  var toolResults = 0
  var toolErrors = 0
  /// Tool results the user approved or rejected in a permission prompt.
  var permissionPrompts = 0
  /// Those prompts by command: the tool's name, or for Bash the command's first two words.
  var askedCommands: [String: Int] = [:]
  var tools: [String: ToolCounts] = [:]
  var skills: [String: Int] = [:]
  /// Agent calls by `subagent_type`, an empty key for calls without one.
  var agentTypes: [String: Int] = [:]

  var totalTokens: Tokens { tokens.values.reduce(into: Tokens()) { $0.add($1) } }

  mutating func add(_ other: DayStats) {
    turns += other.turns
    prompts += other.prompts
    sessions.merge(other.sessions, uniquingKeysWith: +)
    workingSeconds += other.workingSeconds

    for hour in 0..<24 { hours[hour] += other.hours[hour] }

    turnSeconds += other.turnSeconds
    longestRunSeconds = max(longestRunSeconds, other.longestRunSeconds)
    linesAdded += other.linesAdded
    linesRemoved += other.linesRemoved
    files.formUnion(other.files)
    commits += other.commits
    pushes += other.pushes
    pullRequests += other.pullRequests
    compactions += other.compactions
    apiErrors += other.apiErrors
    interruptions += other.interruptions
    rejections += other.rejections
    tokens.merge(other.tokens) { var sum = $0; sum.add($1); return sum }
    efforts.merge(other.efforts, uniquingKeysWith: +)
    fastReplies += other.fastReplies
    timedReplies += other.timedReplies
    toolResults += other.toolResults
    toolErrors += other.toolErrors
    permissionPrompts += other.permissionPrompts
    askedCommands.merge(other.askedCommands, uniquingKeysWith: +)
    tools.merge(other.tools) { ToolCounts(calls: $0.calls + $1.calls, failures: $0.failures + $1.failures, asked: $0.asked + $1.asked) }
    skills.merge(other.skills, uniquingKeysWith: +)
    agentTypes.merge(other.agentTypes, uniquingKeysWith: +)
  }

  /// A day's key, `yyyy-MM-dd` in `calendar`'s time zone.
  static func key(_ date: Date, calendar: Calendar) -> String {
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
  }
}

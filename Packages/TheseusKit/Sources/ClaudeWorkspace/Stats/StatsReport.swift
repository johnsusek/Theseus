import Foundation

/// What the Stats window draws: every stat over three periods with its daily history, and the breakdowns per period.
public struct StatsReport: Sendable, Equatable {
  public var rows: [StatsRow]
  public var breakdowns: [StatsPeriod: [StatsBreakdown]]
}

public enum StatsPeriod: String, CaseIterable, Sendable {
  case today, week, month

  public var days: Int {
    switch self {
    case .today: 1
    case .week: 7
    case .month: 28
    }
  }
}

public enum StatFormat: Sendable {
  case count, percent, duration, decimal
}

public enum Stat: String, CaseIterable, Sendable {
  public enum Group: CaseIterable, Sendable {
    case output, habits, efficiency, other
  }

  case linesAdded, linesRemoved, filesTouched, commits, workingTime, prompts, longestRun, agents
  case activeDays, streak
  case cacheHits, toolFailures, permissionPrompts, medianTurn
  case turns, sessions, outputTokens, thinkingShare, outputPerTurn, slowTurn, compactions, apiErrors, interruptions, rejections, questions, pushes, pullRequests, webSearches, webFetches, fastShare

  public var group: Group {
    switch self {
    case .linesAdded, .linesRemoved, .filesTouched, .commits, .workingTime, .prompts, .longestRun, .agents: .output
    case .activeDays, .streak: .habits
    case .cacheHits, .toolFailures, .permissionPrompts, .medianTurn: .efficiency
    default: .other
    }
  }

  public var format: StatFormat {
    switch self {
    case .workingTime, .longestRun, .medianTurn, .slowTurn: .duration
    case .cacheHits, .toolFailures, .thinkingShare, .fastShare: .percent
    case .outputPerTurn: .decimal
    default: .count
    }
  }
}

public struct StatsRow: Sendable, Equatable, Identifiable {
  public var stat: Stat
  /// Indexed by period; nil where there is nothing to measure.
  public var values: [StatsPeriod: Double]
  /// One value per day for the last 84 days, oldest first. Empty for a stat with no daily history.
  public var daily: [Double?]

  public var id: Stat { stat }
}

public struct StatsBreakdown: Sendable, Equatable, Identifiable {
  public enum Kind: String, CaseIterable, Sendable {
    case projects, models, efforts, tools, mcpServers, skills, agentTypes, askedCommands, hours, apps

    /// One format per value column.
    public var formats: [StatFormat] {
      switch self {
      case .projects: [.duration, .count, .count, .count, .count, .count]
      case .models: [.count, .count, .percent]
      case .tools: [.count, .count, .count]
      case .hours: [.duration]
      default: [.count]
      }
    }
  }

  public struct Row: Sendable, Equatable {
    /// Empty for calls that name no skill or agent type, or sessions with no recorded app.
    public var name: String
    /// A project's full path.
    public var detail: String?
    public var values: [Double?]
  }

  public var kind: Kind
  public var rows: [Row]

  public var id: Kind { kind }
}

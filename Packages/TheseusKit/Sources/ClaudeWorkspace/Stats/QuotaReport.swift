import Foundation

/// The model lines a plan limit can price differently, in the fixed order charts color them.
public enum ModelFamily: String, CaseIterable, Sendable {
  case opus, fable, sonnet, haiku, other

  public init(model: String) {
    if model.contains("fable") || model.contains("mythos") { self = .fable } else if model.contains("opus") { self = .opus } else if model.contains("sonnet") { self = .sonnet } else if model.contains("haiku") { self = .haiku } else { self = .other }
  }
}

/// A plan limit: `weekly_all`, or `weekly_scoped` with its model's name.
public struct LimitID: Hashable, Sendable {
  public var kind: String
  public var scope: String?

  public static let weekly = LimitID(kind: "weekly_all")
  public static let session = LimitID(kind: "session")
}

/// What the Stats window's quota pages draw, from the usage history and the transcripts' 5-minute slices.
public struct QuotaReport: Sendable, Equatable {
  public var burn: [BurnCurve]
  public var perHour: [PerHourTile]
  public var weeks: [WeekWindow]
  public var sessions: [SessionWindow]
  public var rate: ExchangeRate
  public var intervals: [QuotaInterval]
  /// Points per local day for the last 28 days, oldest first, by family; empty until the rate is ready.
  public var dailyPoints: [DailyPoints]
  /// Waste points per local day for the last 28 days, oldest first, by kind; empty until the rate is ready.
  public var dailyWaste: [DailyWaste]
  public var periods: [StatsPeriod: QuotaPeriod]
  /// The local days the daily series and the 5-hour strip cover, oldest first.
  public var days: [Date]
}

public struct BurnCurve: Sendable, Equatable, Identifiable {
  public struct Point: Sendable, Equatable {
    public var hours: Double
    public var percent: Double
  }

  public struct Window: Sendable, Equatable, Identifiable {
    public var resets: Date
    public var points: [Point]
    public var isCurrent: Bool

    public var id: Date { resets }
  }

  public var limit: LimitID
  /// Oldest first; the current window, when there is one, is last.
  public var windows: [Window]
  /// From the latest reading to where the current pace reaches 100% or the reset, whichever is first.
  public var projection: [Point]
  /// When the current pace reaches 100%, if that is before the reset.
  public var runsOut: Date?

  public var id: String { limit.kind + (limit.scope ?? "") }
}

/// Plan points spent per working hour over a span.
public struct PerHourTile: Sendable, Equatable, Identifiable {
  public enum Span: String, Sendable {
    case today, window, lastWindow
  }

  public var span: Span
  /// Nil for all models; a family once the rate can split points by model, or Fable from its own limit.
  public var family: ModelFamily?
  /// True when the points come from the model's own limit rather than the exchange rate.
  public var ownLimit: Bool
  public var points: Double
  public var hours: Double

  public var value: Double? { hours > 0 ? points / hours : nil }
  public var id: String { span.rawValue + (family?.rawValue ?? "") + (ownLimit ? ".own" : "") }
}

/// A weekly all-models window, closed or current.
public struct WeekWindow: Sendable, Equatable, Identifiable {
  public var resets: Date
  public var finalPercent: Double
  public var isCurrent: Bool
  /// Hours between the limit reaching 100% and its reset.
  public var lockoutHours: Double
  /// 5-hour windows that reached 100% inside this week.
  public var fullSessions: Int

  public var id: Date { resets }
}

public struct SessionWindow: Sendable, Equatable, Identifiable {
  public var start: Date
  public var end: Date
  public var finalPercent: Double

  public var id: Date { end }
}

/// Points per million price-weighted tokens for each model family, fitted on the weekly all-models limit.
public struct ExchangeRate: Sendable, Equatable {
  public static let requiredIntervals = 30
  public static let requiredFit = 0.7

  public var coefficients: [ModelFamily: Double]
  /// Fable's own scoped limit, fitted on Fable tokens alone.
  public var fableOwn: Double?
  public var fit: Double?
  /// Intervals with local tokens that the fit used.
  public var intervals: Int

  public var isReady: Bool { intervals >= Self.requiredIntervals && (fit ?? 0) >= Self.requiredFit }
}

/// Two consecutive readings of the weekly all-models limit inside one window.
public struct QuotaInterval: Sendable, Equatable, Identifiable {
  public var start: Date
  public var end: Date
  public var points: Double
  /// Millions of price-weighted tokens spent on this Mac in the interval, by family.
  public var weighted: [ModelFamily: Double]
  /// What the fitted rate says the interval should have cost; nil before a fit exists.
  public var predicted: Double?

  public var isOffMac: Bool { weighted.values.reduce(0, +) == 0 }
  public var id: Date { end }
}

public struct DailyPoints: Sendable, Equatable, Identifiable {
  public var day: Date
  public var points: [ModelFamily: Double]

  public var id: Date { day }
}

public struct DailyWaste: Sendable, Equatable, Identifiable {
  public var day: Date
  public var points: [WasteKind: Double]

  public var id: Date { day }
}

/// The stats that depend on the period picked in the toolbar.
public struct QuotaPeriod: Sendable, Equatable {
  public struct Share: Sendable, Equatable, Identifiable {
    public var name: String
    /// A project's path, or a conversation's session id.
    public var detail: String?
    public var points: Double

    public var id: String { (detail ?? "") + name }
  }

  public struct Turn: Sendable, Equatable, Identifiable {
    public var start: Date
    public var prompt: String?
    public var sessionId: String
    public var project: String
    public var points: Double

    public var id: String { sessionId + start.formatted(.iso8601) }
  }

  /// Rise of the weekly limit in intervals with no activity on this Mac.
  public var offMacIdle: Double
  /// Rise above what local tokens predict, once the rate is ready.
  public var offMacExcess: Double?
  /// The rest are empty until the rate is ready.
  public var projects: [Share]
  public var conversations: [Share]
  public var models: [Share]
  public var agentTypes: [Share]
  public var skills: [Share]
  public var waste: [WasteKind: Double]
  public var turns: [Turn]
}

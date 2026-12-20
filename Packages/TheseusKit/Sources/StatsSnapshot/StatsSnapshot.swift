import Foundation

/// What the desktop widgets draw. The agent writes it to `stats.json` in the app group container and the widget extension only reads it.
public struct StatsSnapshot: Codable, Sendable, Equatable {
  public var writtenAt: Date
  /// The weekly limit over all models; nil until the usage history has a reading of it.
  public var weekly: BurnCurve?
  /// The weekly limit scoped to Fable; nil when the plan has none.
  public var fable: BurnCurve?
  /// The 5-hour session limit; nil until the usage history has a reading of it.
  public var session: BurnCurve?
  /// Conversations from the last 7 days with a reply above 200k tokens of context, newest first.
  public var largeContexts: [LargeContext]

  public init(writtenAt: Date, weekly: BurnCurve?, fable: BurnCurve?, session: BurnCurve?, largeContexts: [LargeContext]) {
    self.writtenAt = writtenAt
    self.weekly = weekly
    self.fable = fable
    self.session = session
    self.largeContexts = largeContexts
  }

  /// The group the agent and the widget extension share. It starts with the team id, so it needs no provisioning profile.
  public static let appGroup = "WX2UGCD2SK.net.johnsolo.Theseus"

  public static var container: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) }

  public static func file(in container: URL) -> URL { container.appending(path: "stats.json") }

  public static func read(from url: URL) throws -> StatsSnapshot {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(StatsSnapshot.self, from: Data(contentsOf: url))
  }

  public func write(to url: URL) throws {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try encoder.encode(self).write(to: url, options: .atomic)
  }
}

/// A plan limit: `weekly_all`, or `weekly_scoped` with its model's name.
public struct LimitID: Hashable, Codable, Sendable {
  public var kind: String
  public var scope: String?

  public init(kind: String, scope: String? = nil) {
    self.kind = kind
    self.scope = scope
  }

  public static let weekly = LimitID(kind: "weekly_all")
  public static let session = LimitID(kind: "session")
}

/// A weekly limit's percent against hours into each of its recent windows, with the current window's forecast.
public struct BurnCurve: Codable, Sendable, Equatable, Identifiable {
  public struct Point: Codable, Sendable, Equatable {
    public var hours: Double
    public var percent: Double

    public init(hours: Double, percent: Double) {
      self.hours = hours
      self.percent = percent
    }
  }

  public struct Window: Codable, Sendable, Equatable, Identifiable {
    public var start: Date
    public var resets: Date
    /// The current window's points run to the time the curve was built, holding the latest reading.
    public var points: [Point]
    public var isCurrent: Bool

    public init(start: Date, resets: Date, points: [Point], isCurrent: Bool) {
      self.start = start
      self.resets = resets
      self.points = points
      self.isCurrent = isCurrent
    }

    public var id: Date { resets }
  }

  public var limit: LimitID
  /// How long each window lasts: 7 days for the weekly limits, 5 hours for the session limit.
  public var length: TimeInterval
  /// Oldest first; the current window, when there is one, is last.
  public var windows: [Window]
  /// The forecast from now to where it reaches 100% or the reset, whichever is first.
  public var projection: [Point]
  /// When the forecast reaches 100%, if that is before the reset.
  public var runsOut: Date?
  /// From now to the reset, the range the earlier weeks' own shapes forecast; empty under two completed weeks and for sessions.
  public var band: [Range]
  /// The credits paying for work since the current window filled; nil while it is not full or credits are off.
  public var credits: CreditsBurn?

  public struct Range: Codable, Sendable, Equatable {
    public var hours: Double
    public var low: Double
    public var high: Double

    public init(hours: Double, low: Double, high: Double) {
      self.hours = hours
      self.low = low
      self.high = high
    }
  }

  public init(limit: LimitID, length: TimeInterval, windows: [Window], projection: [Point], runsOut: Date?, band: [Range], credits: CreditsBurn? = nil) {
    self.limit = limit
    self.length = length
    self.windows = windows
    self.projection = projection
    self.runsOut = runsOut
    self.band = band
    self.credits = credits
  }

  public var id: String { limit.kind + (limit.scope ?? "") }
  public var current: Window? { windows.last { $0.isCurrent } }
  public var percent: Double { current?.points.last?.percent ?? 0 }
  public var hours: Double { length / 3600 }
}

/// Credits left against hours since a limit filled, with a forecast to the limit's reset along its usage profile.
public struct CreditsBurn: Codable, Sendable, Equatable {
  public struct Point: Codable, Sendable, Equatable {
    public var hours: Double
    public var credits: Double

    public init(hours: Double, credits: Double) {
      self.hours = hours
      self.credits = credits
    }
  }

  public var filledAt: Date
  public var resets: Date
  /// From the fill to now, holding the latest reading.
  public var points: [Point]
  /// From now to the reset, or to where the credits run out first.
  public var projection: [Point]
  public var runsOut: Date?

  public init(filledAt: Date, resets: Date, points: [Point], projection: [Point], runsOut: Date?) {
    self.filledAt = filledAt
    self.resets = resets
    self.points = points
    self.projection = projection
    self.runsOut = runsOut
  }

  public var remaining: Double { points.last?.credits ?? 0 }
  public var atReset: Double { projection.last?.credits ?? remaining }
  public var hours: Double { resets.timeIntervalSince(filledAt) / 3600 }
}

/// A conversation whose context went above 200k tokens.
public struct LargeContext: Codable, Sendable, Equatable, Identifiable {
  public var id: String
  public var title: String
  public var project: String
  /// The largest context of any of its replies, in tokens.
  public var peak: Int
  public var lastReply: Date

  public init(id: String, title: String, project: String, peak: Int, lastReply: Date) {
    self.id = id
    self.title = title
    self.project = project
    self.peak = peak
    self.lastReply = lastReply
  }
}

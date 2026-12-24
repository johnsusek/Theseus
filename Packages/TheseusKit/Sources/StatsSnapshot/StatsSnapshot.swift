import Foundation
import TheseusStorage

/// What the desktop widgets draw. The agent writes it to `stats.json` in the app group container and the widget extension only reads it.
public struct StatsSnapshot: Codable, Sendable, Equatable {
  /// When the agent built the snapshot.
  public var writtenAt: Date
  /// The weekly limit over all models; nil until the usage history has a reading of it.
  public var weekly: BurnCurve?
  /// The weekly limit scoped to Fable; nil when the plan has none.
  public var fable: BurnCurve?
  /// The 5-hour session limit; nil until the usage history has a reading of it.
  public var session: BurnCurve?
  /// Conversations from the last 7 days with a reply above 200k tokens of context, newest first.
  public var largeContexts: [LargeContext]

  /// A snapshot of the given curves and large contexts.
  public init(writtenAt: Date, weekly: BurnCurve?, fable: BurnCurve?, session: BurnCurve?, largeContexts: [LargeContext]) {
    self.writtenAt = writtenAt
    self.weekly = weekly
    self.fable = fable
    self.session = session
    self.largeContexts = largeContexts
  }

  /// The group the agent and the widget extension share. It starts with the team id, so it needs no provisioning profile.
  public static let appGroup = "WX2UGCD2SK.net.johnsolo.Theseus"

  /// The app group container's folder; nil when the process is not entitled to the group.
  public static var container: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) }

  /// The snapshot's file, `stats.json`, in `container`.
  public static func file(in container: URL) -> URL { container.appending(path: "stats.json") }

  /// Nil before the agent first writes one.
  public static func read(from url: URL) throws -> StatsSnapshot? { try StoreFile(url, format: .jsonISO8601).read() }

  /// Replaces the file at `url` with this snapshot, as JSON with ISO 8601 dates.
  public func write(to url: URL) throws { try StoreFile(url, format: .jsonISO8601).write(self) }
}

/// A plan limit: `weekly_all`, or `weekly_scoped` with its model's name.
public struct LimitID: Hashable, Codable, Sendable {
  /// The limit's kind as the CLI reports it, such as `weekly_all`, `weekly_scoped` or `session`.
  public var kind: String
  /// The model a scoped limit covers; nil for a limit over all models.
  public var scope: String?

  /// The limit of `kind`, scoped to the model `scope` names.
  public init(kind: String, scope: String? = nil) {
    self.kind = kind
    self.scope = scope
  }

  /// The weekly limit over all models.
  public static let weekly = LimitID(kind: "weekly_all")
  /// The 5-hour session limit.
  public static let session = LimitID(kind: "session")
}

/// A weekly limit's percent against hours into each of its recent windows, with the current window's forecast.
public struct BurnCurve: Codable, Sendable, Equatable, Identifiable {
  /// The percent used at a time in a window.
  public struct Point: Codable, Sendable, Equatable {
    /// Hours since the window started.
    public var hours: Double
    /// Percent of the limit used, from 0 to 100.
    public var percent: Double

    /// The point at `hours` into the window, with `percent` used.
    public init(hours: Double, percent: Double) {
      self.hours = hours
      self.percent = percent
    }
  }

  /// One window of the limit, from its start to its reset, with its readings.
  public struct Window: Codable, Sendable, Equatable, Identifiable {
    /// When the window started.
    public var start: Date
    /// When the window ends and the limit resets.
    public var resets: Date
    /// The current window's points run to the time the curve was built, holding the latest reading.
    public var points: [Point]
    /// Whether the window is the one running now.
    public var isCurrent: Bool

    /// A window from `start` to `resets` with its points.
    public init(start: Date, resets: Date, points: [Point], isCurrent: Bool) {
      self.start = start
      self.resets = resets
      self.points = points
      self.isCurrent = isCurrent
    }

    public var id: Date { resets }
  }

  /// The limit the curve tracks.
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

  /// The forecast's range at one time: the percent the earlier weeks' low and high shapes reach.
  public struct Range: Codable, Sendable, Equatable {
    /// Hours since the current window started.
    public var hours: Double
    /// The low end of the range, in percent.
    public var low: Double
    /// The high end of the range, in percent.
    public var high: Double

    /// The range from `low` to `high` percent at `hours` into the window.
    public init(hours: Double, low: Double, high: Double) {
      self.hours = hours
      self.low = low
      self.high = high
    }
  }

  /// A curve for `limit` from its windows, forecast and band.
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
  /// The window running now; nil when the latest one has reset.
  public var current: Window? { windows.last { $0.isCurrent } }
  /// The percent used in the current window by its latest reading, 0 without one.
  public var percent: Double { current?.points.last?.percent ?? 0 }
  /// The window's length in hours.
  public var hours: Double { length / 3600 }
}

/// Credits left against hours since a limit filled, with a forecast to the limit's reset along its usage profile.
public struct CreditsBurn: Codable, Sendable, Equatable {
  /// The credits left at a time since the limit filled.
  public struct Point: Codable, Sendable, Equatable {
    /// Hours since the limit filled.
    public var hours: Double
    /// Credits left to spend.
    public var credits: Double

    /// The point at `hours` after the fill, with `credits` left.
    public init(hours: Double, credits: Double) {
      self.hours = hours
      self.credits = credits
    }
  }

  /// When the limit's current window reached 100%.
  public var filledAt: Date
  /// When the limit resets and credits stop paying for it.
  public var resets: Date
  /// From the fill to now, holding the latest reading.
  public var points: [Point]
  /// From now to the reset, or to where the credits run out first.
  public var projection: [Point]
  /// When the forecast runs out of credits, if that is before the reset.
  public var runsOut: Date?

  /// A burn from the fill at `filledAt` to the reset at `resets`.
  public init(filledAt: Date, resets: Date, points: [Point], projection: [Point], runsOut: Date?) {
    self.filledAt = filledAt
    self.resets = resets
    self.points = points
    self.projection = projection
    self.runsOut = runsOut
  }

  /// Credits left by the latest reading, 0 without one.
  public var remaining: Double { points.last?.credits ?? 0 }
  /// Credits the forecast leaves at its end; `remaining` when there is no forecast.
  public var atReset: Double { projection.last?.credits ?? remaining }
  /// Hours from the fill to the reset.
  public var hours: Double { resets.timeIntervalSince(filledAt) / 3600 }
}

/// A conversation whose context went above 200k tokens.
public struct LargeContext: Codable, Sendable, Equatable, Identifiable {
  /// The conversation's session id, its transcript's file name.
  public var id: String
  /// The conversation's title; empty when it has none.
  public var title: String
  /// The name of the project the conversation files under.
  public var project: String
  /// The largest context of any of its replies, in tokens.
  public var peak: Int
  /// When its latest large reply came.
  public var lastReply: Date

  /// The conversation `id` with its title, project, peak and last reply.
  public init(id: String, title: String, project: String, peak: Int, lastReply: Date) {
    self.id = id
    self.title = title
    self.project = project
    self.peak = peak
    self.lastReply = lastReply
  }
}

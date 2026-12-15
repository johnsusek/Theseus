import Foundation

/// What the desktop widgets draw. The agent writes it to `stats.json` in the app group container and the widget extension only reads it.
public struct StatsSnapshot: Codable, Sendable, Equatable {
  public var writtenAt: Date
  /// The weekly limit over all models; nil until the usage history has a reading of it.
  public var weekly: BurnCurve?
  /// The weekly limit scoped to Fable; nil when the plan has none.
  public var fable: BurnCurve?

  public init(writtenAt: Date, weekly: BurnCurve?, fable: BurnCurve?) {
    self.writtenAt = writtenAt
    self.weekly = weekly
    self.fable = fable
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
    public var resets: Date
    /// The current window's points run to the time the curve was built, holding the latest reading.
    public var points: [Point]
    public var isCurrent: Bool

    public init(resets: Date, points: [Point], isCurrent: Bool) {
      self.resets = resets
      self.points = points
      self.isCurrent = isCurrent
    }

    public var id: Date { resets }
    public var start: Date { resets.addingTimeInterval(-BurnCurve.length) }
  }

  public static let length: TimeInterval = 7 * 86400
  public static let hours = length / 3600

  public var limit: LimitID
  /// Oldest first; the current window, when there is one, is last.
  public var windows: [Window]
  /// From now to where the last 24 hours' rate reaches 100% or the reset, whichever is first.
  public var projection: [Point]
  /// When the last 24 hours' rate reaches 100%, if that is before the reset.
  public var runsOut: Date?

  public init(limit: LimitID, windows: [Window], projection: [Point], runsOut: Date?) {
    self.limit = limit
    self.windows = windows
    self.projection = projection
    self.runsOut = runsOut
  }

  public var id: String { limit.kind + (limit.scope ?? "") }
  public var current: Window? { windows.last { $0.isCurrent } }
  public var percent: Double { current?.points.last?.percent ?? 0 }
}

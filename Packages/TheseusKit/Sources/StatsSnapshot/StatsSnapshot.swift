import Foundation

/// What the desktop widgets draw. The agent writes it to `stats.json` in the app group container and the widget extension only reads it.
public struct StatsSnapshot: Codable, Sendable, Equatable {
  public var writtenAt: Date
  public var efficiency: EfficiencySection?

  public init(writtenAt: Date, efficiency: EfficiencySection? = nil) {
    self.writtenAt = writtenAt
    self.efficiency = efficiency
  }

  /// The group the agent and the widget extension share. It starts with the team id, so it needs no provisioning profile.
  public static let appGroup = "WX2UGCD2SK.net.johnsolo.Theseus"

  public static var container: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) }

  public static func file(in container: URL) -> URL { container.appending(path: "stats.json") }

  /// The file a widget touches each time the system asks it for a timeline, so the agent collects only for widgets that are placed.
  public static func placedMarker(_ kind: WidgetKind, in container: URL) -> URL { container.appending(path: "placed/\(kind.rawValue)") }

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

public enum WidgetKind: String, Codable, Sendable, CaseIterable {
  case efficiency = "Efficiency"
}

public struct EfficiencySection: Codable, Sendable, Equatable {
  public var tiles: [EfficiencyTile]
  /// The commands the user was asked to approve most over the last 7 days, most asked first.
  public var mostAsked: [AskedCommand]

  public init(tiles: [EfficiencyTile], mostAsked: [AskedCommand]) {
    self.tiles = tiles
    self.mostAsked = mostAsked
  }
}

public struct EfficiencyTile: Codable, Sendable, Equatable {
  public enum Kind: String, Codable, Sendable, CaseIterable {
    case cacheHits, toolFailures, permissionPrompts, medianTurn
  }

  public var kind: Kind
  /// The value over the last 7 days: a fraction for cache hits and tool failures, a count for permission prompts, seconds for the
  /// median turn. Nil when those days have nothing to measure.
  public var value: Double?
  /// One value per day for the last 14 days, oldest first, nil for a day with nothing to measure.
  public var series: [Double?]

  public init(kind: Kind, value: Double?, series: [Double?]) {
    self.kind = kind
    self.value = value
    self.series = series
  }
}

public struct AskedCommand: Codable, Sendable, Equatable {
  public var command: String
  public var count: Int

  public init(command: String, count: Int) {
    self.command = command
    self.count = count
  }
}

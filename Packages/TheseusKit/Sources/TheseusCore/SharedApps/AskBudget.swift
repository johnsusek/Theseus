import Foundation

/// How many `ask` calls each app made today. A day starts at local midnight, and only today's counts are kept.
public struct AskBudget: Codable, Equatable, Sendable {
  public static let daily = 50

  /// Today's date as `yyyy-MM-dd`.
  public var day: String
  /// Calls made today, by app folder path.
  public var counts: [String: Int]

  public init(day: String = "", counts: [String: Int] = [:]) {
    self.day = day
    self.counts = counts
  }

  public static func day(of date: Date) -> String {
    let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
  }

  /// Counts one call from `folder` on `date`, or refuses it once the app made `daily` calls that day.
  public mutating func spend(_ folder: String, on date: Date) -> Bool {
    let today = Self.day(of: date)

    if today != day {
      day = today
      counts = [:]
    }

    guard counts[folder, default: 0] < Self.daily else { return false }

    counts[folder, default: 0] += 1
    return true
  }
}

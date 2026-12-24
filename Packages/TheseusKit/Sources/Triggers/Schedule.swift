import Foundation

/// When a scheduled trigger fires: a cron expression, which `every` and `at` compile to, or one moment.
public enum Schedule: Equatable, Sendable {
  /// Fires at every minute the cron expression matches.
  case cron(Cron)
  /// Fires once, at the given moment.
  case once(Date)

  private static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

  /// Reads `cron`, or `every` (hour, day, weekday, week, once) with `at` (`HH:MM`, `:MM` for hourly, `yyyy-MM-dd HH:mm` for once) and `day` for weekly.
  public init(_ keys: [String: String]) throws {
    if let cron = keys["cron"] {
      guard let parsed = Cron(cron) else { throw TriggerFile.Problem.badValue(key: "cron", value: cron) }

      self = .cron(parsed)
      return
    }

    guard let every = keys["every"] else { throw TriggerFile.Problem.missingKey("every") }

    let at = keys["at"] ?? ""

    if every == "once" {
      let format = DateFormatter()
      format.locale = Locale(identifier: "en_US_POSIX")
      format.dateFormat = "yyyy-MM-dd HH:mm"

      guard let date = format.date(from: at) else { throw TriggerFile.Problem.badValue(key: "at", value: at) }

      self = .once(date)
      return
    }

    let parts = at.split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
    let hour = parts.count == 2 ? parts[0] : nil
    let minute = parts.count == 2 ? parts[1] : nil
    let expression: String

    switch every {
    case "hour":
      // Only an omitted `at` means the top of the hour.
      guard keys["at"] == nil || minute != nil else { throw TriggerFile.Problem.badValue(key: "at", value: at) }

      expression = "\(minute ?? 0) * * * *"
    case "day", "weekday", "week":
      guard let hour, let minute else { throw TriggerFile.Problem.badValue(key: "at", value: at) }

      if every == "week" {
        let day = keys["day"]?.lowercased() ?? ""

        guard let index = Self.weekdays.firstIndex(of: day) else { throw TriggerFile.Problem.badValue(key: "day", value: day) }

        expression = "\(minute) \(hour) * * \(index)"
      } else {
        expression = "\(minute) \(hour) * * \(every == "weekday" ? "1-5" : "*")"
      }
    default:
      throw TriggerFile.Problem.badValue(key: "every", value: every)
    }

    guard let cron = Cron(expression) else { throw TriggerFile.Problem.badValue(key: "at", value: at) }

    self = .cron(cron)
  }

  /// The first time after `date`, nil when there is none.
  public func next(after date: Date, calendar: Calendar = .current) -> Date? {
    switch self {
    case .once(let moment): moment > date ? moment : nil
    case .cron(let cron): cron.next(after: date, calendar: calendar)
    }
  }

  /// The time a run is due for now, if any: the latest time since the trigger was approved and its last scheduled run, looking back at
  /// most seven days, so one run covers every time missed while the Mac slept or the agent was off.
  public func due(approvedAt: Date, runs: [TriggerRun], now: Date, calendar: Calendar = .current) -> Date? {
    let start = max(approvedAt, runs.compactMap(\.scheduledFor).max() ?? .distantPast, now.addingTimeInterval(-7 * 86400))
    return latestDue(after: start, upTo: now, calendar: calendar)
  }

  /// The latest time in (`start`, `end`], the one run that covers every time missed in that span.
  public func latestDue(after start: Date, upTo end: Date, calendar: Calendar = .current) -> Date? {
    switch self {
    case .once(let moment): moment > start && moment <= end ? moment : nil
    case .cron(let cron): cron.latest(after: start, upTo: end, calendar: calendar)
    }
  }
}

/// A five-field cron expression: minute, hour, day of month, month, day of week (0 or 7 is Sunday), each `*`, a number, a range,
/// a list and a `/step`. As in cron, when both day fields are restricted a day matching either one fires.
public struct Cron: Equatable, Sendable {
  /// The minutes it matches, 0 to 59.
  public let minutes: Set<Int>
  /// The hours it matches, 0 to 23.
  public let hours: Set<Int>
  /// The days of the month it matches, 1 to 31.
  public let days: Set<Int>
  /// The months it matches, 1 to 12.
  public let months: Set<Int>
  /// The days of the week it matches, 0 (Sunday) to 6.
  public let weekdays: Set<Int>
  /// Whether the day of month field is `*`.
  public let anyDay: Bool
  /// Whether the day of week field is `*`.
  public let anyWeekday: Bool

  /// Parses a five-field expression; nil when a field is malformed or out of range.
  public init?(_ expression: String) {
    let fields = expression.split(separator: " ").map(String.init)

    guard fields.count == 5,
      let minutes = Self.field(fields[0], 0...59),
      let hours = Self.field(fields[1], 0...23),
      let days = Self.field(fields[2], 1...31),
      let months = Self.field(fields[3], 1...12),
      let weekdays = Self.field(fields[4], 0...7)
    else { return nil }

    self.minutes = minutes
    self.hours = hours
    self.days = days
    self.months = months
    self.weekdays = Set(weekdays.map { $0 % 7 })
    anyDay = fields[2] == "*"
    anyWeekday = fields[4] == "*"
  }

  private static func field(_ text: String, _ range: ClosedRange<Int>) -> Set<Int>? {
    var values = Set<Int>()

    for part in text.split(separator: ",") {
      let pieces = part.split(separator: "/", omittingEmptySubsequences: false)

      guard pieces.count <= 2 else { return nil }

      let step = pieces.count == 2 ? Int(pieces[1]) : 1

      guard let step, step > 0 else { return nil }

      let span: ClosedRange<Int>

      if pieces[0] == "*" {
        span = range
      } else if let dash = pieces[0].firstIndex(of: "-") {
        guard let low = Int(pieces[0][..<dash]), let high = Int(pieces[0][pieces[0].index(after: dash)...]), low <= high else { return nil }

        span = low...high
      } else {
        // Checked before building the span, since `60...59` traps.
        guard let value = Int(pieces[0]), range.contains(value) else { return nil }

        span = value...(pieces.count == 2 ? range.upperBound : value)
      }

      guard range.contains(span.lowerBound), range.contains(span.upperBound) else { return nil }

      values.formUnion(stride(from: span.lowerBound, through: span.upperBound, by: step))
    }

    return values.isEmpty ? nil : values
  }

  private func matchesDay(_ parts: DateComponents) -> Bool {
    guard let day = parts.day, let weekday = parts.weekday else { return false }

    let dayMatches = days.contains(day)
    let weekdayMatches = weekdays.contains(weekday - 1)

    if anyDay || anyWeekday { return dayMatches && weekdayMatches }

    return dayMatches || weekdayMatches
  }

  /// The first matching minute after `date`, searching four years ahead.
  public func next(after date: Date, calendar: Calendar = .current) -> Date? {
    guard let start = calendar.dateInterval(of: .minute, for: date)?.end else { return nil }

    var day = calendar.startOfDay(for: start)

    for _ in 0..<(366 * 4) {
      let parts = calendar.dateComponents([.month, .day, .weekday], from: day)

      if let month = parts.month, months.contains(month), matchesDay(parts) {
        for hour in hours.sorted() {
          for minute in minutes.sorted() {
            guard let found = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day), found >= start else { continue }

            return found
          }
        }
      }

      guard let following = calendar.date(byAdding: .day, value: 1, to: day) else { return nil }

      day = following
    }

    return nil
  }

  /// The latest matching minute in (`start`, `end`], searching back from `end` a day at a time, so a frequent schedule costs no more
  /// than a rare one.
  public func latest(after start: Date, upTo end: Date, calendar: Calendar = .current) -> Date? {
    guard start < end else { return nil }

    let first = calendar.startOfDay(for: start)
    var day = calendar.startOfDay(for: end)

    while day >= first {
      let parts = calendar.dateComponents([.month, .day, .weekday], from: day)

      if let month = parts.month, months.contains(month), matchesDay(parts) {
        for hour in hours.sorted(by: >) {
          for minute in minutes.sorted(by: >) {
            guard let found = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day), found <= end else { continue }

            return found > start ? found : nil
          }
        }
      }

      guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { return nil }

      day = previous
    }

    return nil
  }
}

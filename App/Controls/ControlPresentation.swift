import Foundation

/// The controls listed under one section title, nil for the ungrouped ones.
struct ControlSection: Equatable {
  var title: String?
  var controls: [Control]

  /// Ungrouped controls first, then each group in the order its first control appears.
  static func sections(_ controls: [Control]) -> [ControlSection] {
    var sections: [ControlSection] = []

    for control in controls {
      if let index = sections.firstIndex(where: { $0.title == control.group }) { sections[index].controls.append(control) } else { sections.append(ControlSection(title: control.group, controls: [control])) }
    }

    return sections.filter { $0.title == nil } + sections.filter { $0.title != nil }
  }
}

/// How a finished run reads under its control.
struct ControlStatus: Equatable {
  enum Tone { case succeeded, failed, stopped }

  var tone: Tone
  var text: String

  init(exitCode: Int32, duration: Duration, wasStopped: Bool, kind: Control.Kind) {
    let time = durationText(duration)

    if wasStopped {
      tone = .stopped
      text = String(localized: .controlResultStopped(time: time))
    } else if exitCode != 0 {
      tone = .failed
      text = String(localized: .controlResultExit(code: Int(exitCode), time: time))
    } else {
      tone = .succeeded
      text = String(localized: kind == .toggle ? .controlResultEnded(time: time) : .controlResultDone(time: time))
    }
  }
}

/// "0.4s" and "9.9s" under ten seconds, then whole units: "42s", "1m 5s", "2h 3m".
func durationText(_ duration: Duration) -> String {
  let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18

  if seconds < 10 { return String(format: "%.1fs", seconds) }

  let whole = Int(seconds)

  if whole < 60 { return "\(whole)s" }

  if whole < 3600 { return "\(whole / 60)m \(whole % 60)s" }

  return "\(whole / 3600)h \(whole / 60 % 60)m"
}

/// The param values the user last picked, by project path and control id, kept across launches.
struct ControlValues {
  private static let key = "ControlValues"
  let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) { self.defaults = defaults }

  /// The stored values the control still takes: its params by name, an enum's value among its options, a bool's "true" or "false".
  func values(for control: Control, in project: URL) -> [String: String] {
    let stored = all[project.standardizedFileURL.path]?[control.id] ?? [:]

    return stored.filter { name, value in
      guard let param = control.params.first(where: { $0.name == name }) else { return false }

      switch param.type {
      case .enum: return param.options?.contains(value) == true
      case .bool: return value == "true" || value == "false"
      case .string, .path: return true
      }
    }
  }

  func set(_ value: String, for param: String, of control: Control, in project: URL) {
    var updated = all
    updated[project.standardizedFileURL.path, default: [:]][control.id, default: [:]][param] = value
    defaults.set(updated, forKey: Self.key)
  }

  private var all: [String: [String: [String: String]]] { defaults.dictionary(forKey: Self.key) as? [String: [String: [String: String]]] ?? [:] }
}

extension Control {
  /// The server's page without its scheme, such as localhost:5173.
  var address: String? { url?.replacing(/^[a-z]+:\/\//, with: "") }

  /// Whether a run needs the user to fill in a param first: a string or path with neither a stored value nor a default.
  func lacksValues(_ stored: [String: String]) -> Bool {
    params.contains { param in
      guard param.type == .string || param.type == .path else { return false }

      return (stored[param.name] ?? param.default ?? "").isEmpty
    }
  }
}

/// The project's runs as the window shows them: the Activity list, and one line of status.
struct ControlActivity: Equatable {
  struct Entry: Equatable {
    var control: Control
    var run: ControlRun
  }

  /// In the controls' own order.
  var entries: [Entry] = []
  /// When a run that ended well leaves the list, so the window knows when to look again.
  var nextChange: Date?

  var runningCount: Int { entries.count { $0.run.isRunning } }
  var needsAttention: Bool { entries.contains { $0.run.needsAttention } }

  init(controls: [Control], runs: [String: ControlRun], now: Date) {
    for control in controls {
      guard let run = runs[control.id], run.isListed(at: now) else { continue }

      entries.append(Entry(control: control, run: run))

      if let ended = run.ended, !run.needsAttention { nextChange = min(nextChange ?? .distantFuture, ended.addingTimeInterval(ControlRun.lingers)) }
    }
  }

  /// The running buttons, else the failures not yet seen, else the button that just ended well. Running toggles say nothing: they are
  /// the normal state of a project with servers.
  var status: String? {
    let running = entries.filter { $0.run.isRunning && $0.control.kind == .button }.map(\.control.title)

    if !running.isEmpty { return String(localized: .controlStatusRunning(controls: running.formatted(.list(type: .and)))) }

    let failed = entries.filter(\.run.needsAttention)

    if failed.count > 1 { return String(localized: .controlStatusFailedMany(count: failed.count)) }

    if let entry = failed.first, case .finished(let exitCode, _) = entry.run.state { return String(localized: entry.control.kind == .toggle ? .controlStatusQuit(control: entry.control.title, code: Int(exitCode)) : .controlStatusFailed(control: entry.control.title, code: Int(exitCode))) }

    guard let entry = entries.last(where: { $0.control.kind == .button }), case .finished(_, let duration) = entry.run.state else { return nil }

    return String(localized: .controlStatusSucceeded(control: entry.control.title, time: durationText(duration)))
  }
}

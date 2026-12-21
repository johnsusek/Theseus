import AppKit
import TheseusCore

/// One launch.json configuration or tasks.json task as the Run sidebar shows it.
struct ServerListRow: Equatable, Identifiable, SidebarRow {
  enum State { case stopped, starting, running, failed, done }

  var job: PreviewServers.JobID
  var address: String?
  var state: State
  /// How a failed server ended, or how long a finished task took.
  var ending: String?
  /// Whether it has run, so the bottom panel has its log.
  var hasLog: Bool
  var name: String { job.name }
  var isTask: Bool { job.isTask }
  var id: String { (isTask ? "task/" : "server/") + name }
  var isRunning: Bool { state == .running || state == .starting }
  var linkKind: ItemLink.Kind? { isTask ? .task : .server }
  var linkKey: String { name }
  var linkTitle: String { name }

  /// The status symbol, its spoken label and its color.
  var mark: (symbol: String, label: String, color: NSColor) {
    switch state {
    case .running: ("circle.fill", String(localized: .statusRunning), .systemGreen)
    case .starting: ("circle.dotted", String(localized: .serverStarting), .systemOrange)
    case .failed: ("exclamationmark.triangle.fill", String(localized: .serverFailed), .systemRed)
    case .stopped: ("circle", String(localized: .serverStopped), .tertiaryLabelColor)
    case .done: ("checkmark.circle", String(localized: .serverDone), .secondaryLabelColor)
    }
  }

  @MainActor
  init(_ entry: WindowServers.Entry) {
    let run = entry.run
    job = entry.id
    address = entry.address?.replacing(/^[a-z]+:\/\//, with: "")
    hasLog = run != nil
    state = .stopped

    if let run {
      if run.isRunning { state = run.isReady ? .running : .starting }
      if run.failed { state = .failed }
      if run.succeeded { state = .done }
    }

    ending = state == .failed || state == .done ? run?.menuStatus(now: .now) : nil
  }
}

import AppKit
import TheseusCore

extension WindowServers {
  /// A launch configuration, task or leftover run of the project, with its state as it was when the entry was made. The Servers menu,
  /// the Run sidebar and the Viewer show it, and the Projects window's Run pane shows one of any project.
  struct Entry: Equatable, SidebarRow {
    enum State { case stopped, starting, running, failed, done }

    let id: PreviewServers.JobID
    let run: PreviewServers.Run?
    let configured: Bool
    /// The running server's address, else the configured one.
    let address: String?
    let state: State
    /// How a failed server ended, or how long a finished task took.
    let ending: String?
    /// The command line as written, a shell task's without its `zsh -c`; empty for a server Theseus only attached to.
    let command: String
    /// The latest run's last line of output.
    let lastLine: String?

    @MainActor
    init(id: PreviewServers.JobID, run: PreviewServers.Run?, configured: Bool, configuredAddress: String?, configuredCommand: [String]?) {
      var state = State.stopped

      if let run {
        if run.isRunning { state = run.isReady ? .running : .starting }
        if run.failed { state = .failed }
        if run.succeeded { state = .done }
      }

      self.id = id
      self.run = run
      self.configured = configured
      self.state = state
      address = run?.isRunning == true ? run?.url?.absoluteString : configuredAddress
      ending = state == .failed || state == .done ? run?.menuStatus(now: .now) : nil
      let line = configuredCommand?.joined(separator: " ") ?? run?.commandLine.map { String($0.trimmingPrefix("$ ")) } ?? ""
      command = String(line.trimmingPrefix("/bin/zsh -c "))
      lastLine = run?.lastLine
    }

    var name: String { id.name }
    var isRunning: Bool { state == .running || state == .starting }
    /// The address without its scheme.
    var host: String? { address?.replacing(/^[a-z]+:\/\//, with: "") }
    /// The Run list's second line: a task's last line of output, else how it ended, else its address, else its command.
    var detail: String {
      if state == .starting { return String(localized: .serverStarting) }

      return (id.isTask ? lastLine : nil) ?? ending ?? host ?? command
    }
    var linkKind: ItemLink.Kind? { id.isTask ? .task : .server }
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

    static func == (lhs: Entry, rhs: Entry) -> Bool {
      lhs.id == rhs.id && lhs.run === rhs.run && lhs.configured == rhs.configured && lhs.address == rhs.address && lhs.state == rhs.state && lhs.ending == rhs.ending && lhs.command == rhs.command && lhs.lastLine == rhs.lastLine
    }
  }
}

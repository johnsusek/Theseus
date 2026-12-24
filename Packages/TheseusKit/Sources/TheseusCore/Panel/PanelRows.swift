import Foundation

/// The bottom panel's rows and the one selected: the project's servers that have run, then Claude's background shells while they run,
/// then the window's terminals, each in the order it first appeared. A row is selected whenever there is one.
public struct PanelRows: Equatable {
  /// What a row shows, which is also its id.
  public enum Source: Hashable {
    /// A `.claude/launch.json` server.
    case job(PreviewServers.JobID)
    /// A background Bash command, by its CLI task id.
    case shell(String)
    /// A terminal, numbered in the order the window opened them.
    case terminal(Int)
  }

  /// One row of the panel's list.
  public struct Row: Equatable, Identifiable {
    public let id: Source
    /// The row's title.
    public var name: String
    /// False once a server has quit or a terminal's shell has exited.
    public var isRunning = true

    /// The row shows a server.
    public var isJob: Bool {
      if case .job = id { return true }

      return false
    }

    /// The row shows a background shell.
    public var isShell: Bool {
      if case .shell = id { return true }

      return false
    }

    /// Makes a row, running unless told otherwise.
    public init(id: Source, name: String, isRunning: Bool = true) {
      self.id = id
      self.name = name
      self.isRunning = isRunning
    }
  }

  /// A server as ``showJobs(_:)`` takes it.
  public struct Job: Equatable {
    public var id: PreviewServers.JobID
    /// The server's process is running.
    public var isRunning: Bool

    /// Makes a server entry.
    public init(id: PreviewServers.JobID, isRunning: Bool) {
      self.id = id
      self.isRunning = isRunning
    }
  }

  /// The rows in the order the panel lists them.
  public private(set) var list: [Row] = []
  /// The selected row's id; nil only when there are no rows.
  public private(set) var selectedId: Source?
  private var terminalCount = 0

  /// The selected row.
  public var selected: Row? { list.first { $0.id == selectedId } }

  /// A terminal's name when it runs a command: the command's first line, at most 60 characters.
  public static func commandTitle(_ code: String?) -> String? {
    guard let line = code?.split(whereSeparator: \.isNewline).first?.trimmingCharacters(in: .whitespaces), !line.isEmpty else { return nil }

    return String(line.prefix(60))
  }

  /// Takes the project's servers as they are now. Ones already listed keep their place, new ones follow the last server, and ones no
  /// longer offered go.
  public mutating func showJobs(_ jobs: [Job]) {
    var rows: [Row] = []

    for row in list where row.isJob {
      guard let job = jobs.first(where: { .job($0.id) == row.id }) else { continue }

      rows.append(Row(id: row.id, name: row.name, isRunning: job.isRunning))
    }

    for job in jobs where !rows.contains(where: { $0.id == .job(job.id) }) {
      rows.append(Row(id: .job(job.id), name: job.id.name, isRunning: job.isRunning))
    }

    replace(with: rows + list.filter { !$0.isJob })
  }

  /// Takes the running shells, by task id and name. Ones already listed keep their place, new ones follow the last shell, and ones that
  /// stopped go.
  public mutating func showShells(_ shells: [(id: String, name: String)]) {
    var rows = list.filter(\.isJob)

    for row in list where row.isShell {
      guard case .shell(let id) = row.id, let shell = shells.first(where: { $0.id == id }) else { continue }

      rows.append(Row(id: row.id, name: shell.name))
    }

    for shell in shells where !rows.contains(where: { $0.id == .shell(shell.id) }) { rows.append(Row(id: .shell(shell.id), name: shell.name)) }

    replace(with: rows + list.filter { !$0.isJob && !$0.isShell })
  }

  /// Adds a terminal after every other row and selects it.
  public mutating func addTerminal(named name: String) -> Source {
    terminalCount += 1

    let id = Source.terminal(terminalCount)

    list.append(Row(id: id, name: name))
    selectedId = id
    return id
  }

  /// The terminal's shell exited; its row stays until it is closed.
  public mutating func end(_ id: Source) {
    guard let index = list.firstIndex(where: { $0.id == id }) else { return }

    list[index].isRunning = false
  }

  /// Removes the row, selecting the one that takes its place.
  public mutating func close(_ id: Source) {
    replace(with: list.filter { $0.id != id })
  }

  /// Selects the row with `id`; does nothing when no row has it.
  public mutating func select(_ id: Source) {
    guard list.contains(where: { $0.id == id }) else { return }

    selectedId = id
  }

  /// When the selected row goes, the row that took its place is selected, else the last one.
  private mutating func replace(with rows: [Row]) {
    let index = list.firstIndex { $0.id == selectedId } ?? 0

    list = rows

    if selected == nil { selectedId = rows.isEmpty ? nil : rows[min(index, rows.count - 1)].id }
  }

  /// Makes an empty list.
  public init() {}
}

import Foundation

/// The bottom panel's rows and the one selected: the project's servers that have run, then the window's terminals, each in the order
/// it first appeared. A row is selected whenever there is one.
public struct PanelRows: Equatable {
  public enum Source: Hashable {
    case server(String)
    case terminal(Int)
  }

  public struct Row: Equatable, Identifiable {
    public let id: Source
    public var name: String
    /// False once a server has quit or a terminal's shell has exited.
    public var isRunning = true

    public var isServer: Bool {
      if case .server = id { return true }

      return false
    }

    public init(id: Source, name: String, isRunning: Bool = true) {
      self.id = id
      self.name = name
      self.isRunning = isRunning
    }
  }

  public struct Server: Equatable {
    public var name: String
    public var isRunning: Bool

    public init(name: String, isRunning: Bool) {
      self.name = name
      self.isRunning = isRunning
    }
  }

  public private(set) var list: [Row] = []
  public private(set) var selectedId: Source?
  private var terminalCount = 0

  public var selected: Row? { list.first { $0.id == selectedId } }

  /// A terminal's name when it runs a command: the command's first line, at most 60 characters.
  public static func commandTitle(_ code: String?) -> String? {
    guard let line = code?.split(whereSeparator: \.isNewline).first?.trimmingCharacters(in: .whitespaces), !line.isEmpty else { return nil }

    return String(line.prefix(60))
  }

  /// Takes the project's servers as they are now. Ones already listed keep their place, new ones follow the last server, and ones no
  /// longer offered go.
  public mutating func showServers(_ servers: [Server]) {
    var rows: [Row] = []

    for row in list where row.isServer {
      guard let server = servers.first(where: { .server($0.name) == row.id }) else { continue }

      rows.append(Row(id: row.id, name: row.name, isRunning: server.isRunning))
    }

    for server in servers where !rows.contains(where: { $0.id == .server(server.name) }) {
      rows.append(Row(id: .server(server.name), name: server.name, isRunning: server.isRunning))
    }

    replace(with: rows + list.filter { !$0.isServer })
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

  public mutating func close(_ id: Source) {
    replace(with: list.filter { $0.id != id })
  }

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

  public init() {}
}

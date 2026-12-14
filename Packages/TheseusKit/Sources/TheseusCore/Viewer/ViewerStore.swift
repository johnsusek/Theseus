import Foundation

/// What a conversation's Viewer keeps across launches: its visibility, what the user opened, and its tabs.
public struct ViewerState: Codable, Equatable, Sendable {
  public var opened: [ViewerEntry] = []
  /// The open tabs in order, the start page's by its id alone.
  public var tabs: [ViewerEntry] = []
  /// The ids of the pinned tabs among them.
  public var pinned: [String] = []
  public var selection: String?
  public var isShown: Bool?

  public init(opened: [ViewerEntry] = [], tabs: [ViewerEntry] = [], pinned: [String] = [], selection: String? = nil, isShown: Bool? = nil) {
    self.opened = opened
    self.tabs = tabs
    self.pinned = pinned
    self.selection = selection
    self.isShown = isShown
  }
}

/// Each conversation's Viewer state, by session id, in a file beside the workspace's records.
@MainActor
public final class ViewerStore {
  /// Posted when a conversation's tabs change, for the start pages that list other conversations' tabs.
  public static let tabsChanged = Notification.Name("ViewerTabsChanged")
  private let file: URL
  private var states: [String: ViewerState] = [:]
  private var scheduledWrite: Task<Void, Never>?
  private var diskWrite: Task<Void, Never>?
  private var revision = 0

  public init(directory: URL) {
    file = directory.appending(path: "viewer-tabs.json")
    states = read(file) ?? [:]
  }

  private func read<Value: Decodable>(_ url: URL) -> Value? {
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }

    do {
      return try JSONDecoder().decode(Value.self, from: Data(contentsOf: url))
    } catch {
      log.error("Could not read the Viewer's tabs at \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  public subscript(session: String) -> ViewerState? {
    get { states[session] }
    set {
      guard newValue != states[session] else { return }

      states[session] = newValue
      scheduleWrite()
      NotificationCenter.default.post(name: Self.tabsChanged, object: self)
    }
  }

  public func setShown(_ shown: Bool, for session: String) {
    var state = states[session] ?? ViewerState()
    guard shown != (state.isShown ?? false) else { return }

    state.isShown = shown
    states[session] = state
    scheduleWrite()
  }

  private func scheduleWrite() {
    revision += 1
    guard scheduledWrite == nil else { return }

    scheduledWrite = Task { [weak self] in
      do {
        try await Task.sleep(for: .milliseconds(350))
      } catch {
        return
      }

      guard !Task.isCancelled, let self else { return }

      scheduledWrite = nil
      writeSnapshot()
    }
  }

  /// Writes the latest state and waits for any earlier write before quitting.
  public func flush() async {
    while true {
      let revision = revision

      if let scheduledWrite {
        scheduledWrite.cancel()
        self.scheduledWrite = nil
        writeSnapshot()
      }

      await diskWrite?.value
      if revision == self.revision { return }
    }
  }

  private func writeSnapshot() {
    let previous = diskWrite
    diskWrite = Task.detached(priority: .utility) { [states, file] in
      await previous?.value
      Self.write(states, to: file)
    }
  }

  private nonisolated static func write(_ value: [String: ViewerState], to url: URL) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

    do {
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try encoder.encode(value).write(to: url, options: .atomic)
    } catch {
      log.error("Could not save the Viewer's tabs to \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
  }
}

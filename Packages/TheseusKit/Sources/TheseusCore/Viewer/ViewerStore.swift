import Foundation

/// What a conversation's Viewer keeps across launches: what the user opened, and its tabs.
public struct ViewerState: Codable, Equatable, Sendable {
  public var opened: [ViewerEntry] = []
  /// The open tabs in order, the start page's by its id alone.
  public var tabs: [ViewerEntry] = []
  /// Local addresses and titles for project tabs that differ from where they were pinned.
  public var places: [ViewerEntry]?
  public var selection: String?

  public init(opened: [ViewerEntry] = [], tabs: [ViewerEntry] = [], places: [ViewerEntry]? = nil, selection: String? = nil) {
    self.opened = opened
    self.tabs = tabs
    self.places = places
    self.selection = selection
  }
}

/// Each conversation's Viewer state, by session id, and each project's pinned tabs, by its path, in files beside the workspace's records.
@MainActor
public final class ViewerStore {
  /// Posted when a project's pinned tabs change, for its Viewers to open or close them.
  public static let pinsChanged = Notification.Name("ViewerPinsChanged")
  /// Posted when a conversation's tabs change, for the start pages that list other conversations' tabs.
  public static let tabsChanged = Notification.Name("ViewerTabsChanged")
  private let file: URL
  private let pinsFile: URL
  private var states: [String: ViewerState] = [:]
  private var pins: [String: [ViewerEntry]] = [:]
  private enum PendingWrite { case states, pins }
  private var pending: Set<PendingWrite> = []
  private var scheduledWrite: Task<Void, Never>?
  private var diskWrite: Task<Void, Never>?
  private var revision = 0
  public private(set) var readErrors: [URL: any Error] = [:]

  public init(directory: URL) {
    file = directory.appending(path: "viewer-tabs.json")
    pinsFile = directory.appending(path: "viewer-pins.json")
    loadStates()
    loadPins()
  }

  /// A project's pinned tabs in order, each where it was when pinned, for a Viewer that has not opened it yet.
  public func pinned(in project: URL) -> [ViewerEntry] { pins[project.path] ?? [] }

  public func pin(_ entry: ViewerEntry, in project: URL) {
    guard readErrors[pinsFile] == nil else { return }

    let entries = pinned(in: project)
    guard !entry.address.isEmpty, !entries.contains(where: { $0.id == entry.id }) else { return }

    setPinned(entries + [entry], in: project)
  }

  public func unpin(_ id: String, in project: URL) {
    guard readErrors[pinsFile] == nil else { return }

    setPinned(pinned(in: project).filter { $0.id != id }, in: project)
  }

  /// Puts `entry` in the pin `id`'s place, as a renamed file's pin follows it.
  public func replacePin(_ id: String, with entry: ViewerEntry, in project: URL) {
    guard readErrors[pinsFile] == nil else { return }

    var entries = pinned(in: project)
    guard let index = entries.firstIndex(where: { $0.id == id }) else { return }

    entries[index] = entry
    setPinned(entries, in: project)
  }

  public func movePin(_ id: String, to destination: Int, in project: URL) {
    guard readErrors[pinsFile] == nil else { return }

    var entries = pinned(in: project)
    guard let index = entries.firstIndex(where: { $0.id == id }) else { return }

    let entry = entries.remove(at: index)
    entries.insert(entry, at: min(max(0, destination), entries.count))
    setPinned(entries, in: project)
  }

  private func setPinned(_ entries: [ViewerEntry], in project: URL) {
    guard entries != pinned(in: project) else { return }

    pins[project.path] = entries.isEmpty ? nil : entries
    scheduleWrite(.pins)
    NotificationCenter.default.post(name: Self.pinsChanged, object: self)
  }

  /// Retries the files whose writes are blocked. Healthy stores can have newer state waiting to be saved.
  public func reloadUnreadableFiles() {
    if readErrors[file] != nil, loadStates() {
      NotificationCenter.default.post(name: Self.tabsChanged, object: self)
    }

    if readErrors[pinsFile] != nil, loadPins() {
      NotificationCenter.default.post(name: Self.pinsChanged, object: self)
    }
  }

  @discardableResult
  private func loadStates() -> Bool {
    guard let loaded: [String: ViewerState] = read(file) else { return false }

    states = loaded
    return true
  }

  @discardableResult
  private func loadPins() -> Bool {
    guard let loaded: [String: [ViewerEntry]] = read(pinsFile) else { return false }

    pins = loaded
    return true
  }

  private func read<Value: Decodable>(_ url: URL) -> [String: Value]? {
    do {
      let loaded = try JSONDecoder().decode([String: Value].self, from: Data(contentsOf: url))
      readErrors[url] = nil
      return loaded
    } catch CocoaError.fileReadNoSuchFile {
      readErrors[url] = nil
      return [:]
    } catch {
      log.error("Could not read Viewer state at \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      readErrors[url] = error
      return nil
    }
  }

  public subscript(session: String) -> ViewerState? {
    get { states[session] }
    set {
      guard readErrors[file] == nil, newValue != states[session] else { return }

      states[session] = newValue
      scheduleWrite(.states)
      NotificationCenter.default.post(name: Self.tabsChanged, object: self)
    }
  }

  private func scheduleWrite(_ change: PendingWrite) {
    pending.insert(change)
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
    let states = pending.contains(.states) ? self.states : nil
    let pins = pending.contains(.pins) ? self.pins : nil
    pending.removeAll()
    diskWrite = Task.detached(priority: .utility) { [file, pinsFile] in
      await previous?.value

      if let states { Self.write(states, to: file) }

      if let pins { Self.write(pins, to: pinsFile) }
    }
  }

  private nonisolated static func write(_ value: some Encodable, to url: URL) {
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

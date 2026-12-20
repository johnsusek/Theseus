import Foundation
import TheseusStorage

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
/// Reading the pinned tabs inside `keepCurrent` follows their changes, and reading `tabsRevision` follows any conversation's tabs.
@MainActor @Observable
public final class ViewerStore {
  /// Ignored: a Viewer reads its own state often, and the start pages follow `tabsRevision` instead.
  @ObservationIgnored private var states: StoredValue<[String: ViewerState]>
  private var pins: StoredValue<[String: [ViewerEntry]]>
  /// Bumped whenever a conversation's state changes, for the start pages that list other conversations' tabs.
  public private(set) var tabsRevision = 0
  private enum PendingWrite { case states, pins }
  @ObservationIgnored private var pending: Set<PendingWrite> = []
  @ObservationIgnored private var scheduledWrite: Task<Void, Never>?
  @ObservationIgnored private var diskWrite: Task<Void, Never>?
  @ObservationIgnored private var revision = 0

  /// The files that exist but did not read, whose writes are blocked.
  public var readErrors: [URL: any Error] { [states.file.url: states.readError, pins.file.url: pins.readError].compactMapValues { $0 } }

  public init(directory: URL) {
    states = StoredValue(StoreFile(directory.appending(path: "viewer-tabs.json")), default: [:])
    pins = StoredValue(StoreFile(directory.appending(path: "viewer-pins.json")), default: [:])
  }

  /// A project's pinned tabs in order, each where it was when pinned, for a Viewer that has not opened it yet.
  public func pinned(in project: URL) -> [ViewerEntry] { pins.value[project.path] ?? [] }

  public func pin(_ entry: ViewerEntry, in project: URL) {
    guard pins.readError == nil else { return }

    let entries = pinned(in: project)
    guard !entry.address.isEmpty, !entries.contains(where: { $0.id == entry.id }) else { return }

    setPinned(entries + [entry], in: project)
  }

  public func unpin(_ id: String, in project: URL) {
    guard pins.readError == nil else { return }

    setPinned(pinned(in: project).filter { $0.id != id }, in: project)
  }

  /// Puts `entry` in the pin `id`'s place, as a renamed file's pin follows it.
  public func replacePin(_ id: String, with entry: ViewerEntry, in project: URL) {
    guard pins.readError == nil else { return }

    var entries = pinned(in: project)
    guard let index = entries.firstIndex(where: { $0.id == id }) else { return }

    entries[index] = entry
    setPinned(entries, in: project)
  }

  public func movePin(_ id: String, to destination: Int, in project: URL) {
    guard pins.readError == nil else { return }

    var entries = pinned(in: project)
    guard let index = entries.firstIndex(where: { $0.id == id }) else { return }

    let entry = entries.remove(at: index)
    entries.insert(entry, at: min(max(0, destination), entries.count))
    setPinned(entries, in: project)
  }

  private func setPinned(_ entries: [ViewerEntry], in project: URL) {
    guard entries != pinned(in: project) else { return }

    pins.value[project.path] = entries.isEmpty ? nil : entries
    scheduleWrite(.pins)
  }

  /// Retries the files whose writes are blocked. Healthy stores can have newer state waiting to be saved.
  public func reloadUnreadableFiles() {
    if states.readError != nil {
      states.reload()

      if states.readError == nil { tabsRevision += 1 }
    }

    if pins.readError != nil { pins.reload() }
  }

  public subscript(session: String) -> ViewerState? {
    get { states.value[session] }
    set {
      guard states.readError == nil, newValue != states.value[session] else { return }

      states.value[session] = newValue
      scheduleWrite(.states)
      tabsRevision += 1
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
    let states = pending.contains(.states) ? self.states.value : nil
    let pins = pending.contains(.pins) ? self.pins.value : nil
    pending.removeAll()
    diskWrite = Task.detached(priority: .utility) { [statesFile = self.states.file, pinsFile = self.pins.file] in
      await previous?.value

      if let states { Self.write(states, to: statesFile) }

      if let pins { Self.write(pins, to: pinsFile) }
    }
  }

  private nonisolated static func write<Value: Codable>(_ value: Value, to file: StoreFile<Value>) {
    do {
      try file.write(value)
    } catch {
      log.error("Could not save the Viewer's tabs to \(file.url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
  }
}

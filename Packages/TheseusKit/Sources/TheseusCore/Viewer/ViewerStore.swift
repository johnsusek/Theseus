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
  /// Not followed: a Viewer reads its own state often, and the start pages follow `tabsRevision` instead.
  @ObservationIgnored private let states: DebouncedValue<[String: ViewerState]>
  @ObservationIgnored private let pins: DebouncedValue<[String: [ViewerEntry]]>
  /// Bumped whenever a conversation's state changes, for the start pages that list other conversations' tabs.
  public private(set) var tabsRevision = 0

  /// The files that exist but did not read, whose writes are blocked.
  public var readErrors: [URL: any Error] { [states.url: states.readError, pins.url: pins.readError].compactMapValues { $0 } }

  public init(directory: URL) {
    states = DebouncedValue(StoreFile(directory.appending(path: "viewer-tabs.json")), default: [:], delay: .milliseconds(350))
    pins = DebouncedValue(StoreFile(directory.appending(path: "viewer-pins.json")), default: [:], delay: .milliseconds(350))
  }

  /// A project's pinned tabs in order, each where it was when pinned, for a Viewer that has not opened it yet.
  public func pinned(in project: URL) -> [ViewerEntry] {
    access(keyPath: \.pins)
    return pins.value[project.path] ?? []
  }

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

    withMutation(keyPath: \.pins) { pins.change { $0[project.path] = entries.isEmpty ? nil : entries } }
  }

  /// Retries the files whose writes are blocked. Healthy stores can have newer state waiting to be saved.
  public func reloadUnreadableFiles() {
    if states.readError != nil {
      states.reloadIfUnreadable()

      if states.readError == nil { tabsRevision += 1 }
    }

    if pins.readError != nil { withMutation(keyPath: \.pins) { pins.reloadIfUnreadable() } }
  }

  public subscript(session: String) -> ViewerState? {
    get { states.value[session] }
    set {
      guard states.readError == nil, newValue != states.value[session] else { return }

      states.change { $0[session] = newValue }
      tabsRevision += 1
    }
  }

  /// The sessions that have saved state.
  var sessionIds: Set<String> { Set(states.value.keys) }

  func forget(_ sessions: Set<String>) {
    guard states.readError == nil, !sessionIds.isDisjoint(with: sessions) else { return }

    states.change { states in states = states.filter { !sessions.contains($0.key) } }
    tabsRevision += 1
  }

  /// Writes the latest state and waits for any earlier write before quitting.
  public func flush() async {
    await states.flush()
    await pins.flush()
  }
}

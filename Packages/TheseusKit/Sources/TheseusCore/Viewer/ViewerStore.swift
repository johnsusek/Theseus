import Foundation
import TheseusStorage

/// What a conversation's Viewer keeps across launches: what the user opened, and its tabs.
public struct ViewerState: Codable, Equatable, Sendable {
  /// The pages and files the user opened.
  public var opened: [ViewerEntry] = []
  /// The open tabs in order, the start page's by its id alone.
  public var tabs: [ViewerEntry] = []
  /// Local addresses and titles for project tabs that differ from where they were pinned.
  public var places: [ViewerEntry]?
  /// The selected tab's id.
  public var selection: String?

  public init(opened: [ViewerEntry] = [], tabs: [ViewerEntry] = [], places: [ViewerEntry]? = nil, selection: String? = nil) {
    self.opened = opened
    self.tabs = tabs
    self.places = places
    self.selection = selection
  }
}

/// Each conversation's Viewer state, by session id, in `viewer-tabs.json` beside the workspace's records. Reading `tabsRevision`
/// follows any conversation's tabs.
@MainActor @Observable
public final class ViewerStore {
  /// Not followed: a Viewer reads its own state often, and the start pages follow `tabsRevision` instead.
  @ObservationIgnored private let states: DebouncedValue<[String: ViewerState]>
  /// Bumped whenever a conversation's state changes, for the start pages that list other conversations' tabs.
  public private(set) var tabsRevision = 0

  /// The file's read error, which blocks its writes.
  public var readError: (any Error)? { states.readError }
  /// The location of `viewer-tabs.json`.
  public var url: URL { states.url }

  /// Reads `viewer-tabs.json` in `directory`.
  public init(directory: URL) { states = DebouncedValue(StoreFile(directory.appending(path: "viewer-tabs.json")), default: [:], delay: .milliseconds(350)) }

  /// Retries the file when its writes are blocked. A healthy one can have newer state waiting to be saved.
  public func reloadIfUnreadable() {
    guard states.readError != nil else { return }

    states.reloadIfUnreadable()
    if states.readError == nil { tabsRevision += 1 }
  }

  /// The Viewer state of `session`. Setting it saves after a short delay, and does nothing while the file's read error blocks writes.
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
  public func flush() async { await states.flush() }
}

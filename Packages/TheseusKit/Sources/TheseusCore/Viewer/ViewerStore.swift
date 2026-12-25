import Foundation
import TheseusStorage

/// What a window's Viewer keeps across launches: what the user opened, and its tabs.
public struct ViewerState: Codable, Equatable, Sendable {
  /// The pages and files the user opened.
  public var opened: [ViewerEntry] = []
  /// The open tabs in order, the start page's by its id alone.
  public var tabs: [ViewerEntry] = []
  /// Local addresses and titles for pinned tabs that differ from where they were pinned.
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

/// Each window's Viewer state, by the key ``ViewerRecord`` makes from its project, in `viewers.json` beside the workspace's records.
@MainActor
public final class ViewerStore {
  private let states: DebouncedValue<[String: ViewerState]>

  /// The file's read error, which blocks its writes.
  public var readError: (any Error)? { states.readError }
  /// The location of `viewers.json`.
  public var url: URL { states.url }

  /// Reads `viewers.json` in `directory`.
  public init(directory: URL) { states = DebouncedValue(StoreFile(directory.appending(path: "viewers.json")), default: [:], delay: .milliseconds(350)) }

  /// Retries the file when its writes are blocked. A healthy one can have newer state waiting to be saved.
  public func reloadIfUnreadable() {
    if states.readError != nil { states.reloadIfUnreadable() }
  }

  /// The Viewer state saved under `key`. Setting it saves after a short delay, and does nothing while the file's read error blocks
  /// writes.
  public subscript(key: String) -> ViewerState? {
    get { states.value[key] }
    set {
      guard states.readError == nil, newValue != states.value[key] else { return }

      states.change { $0[key] = newValue }
    }
  }

  /// Writes the latest state and waits for any earlier write before quitting.
  public func flush() async { await states.flush() }
}

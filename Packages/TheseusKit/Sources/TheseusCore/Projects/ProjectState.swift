import Foundation
import Observation
import TheseusStorage

extension TranscriptLevel: Codable {}

/// What a project keeps across launches, shared by its windows: its sidebar filter and transcript level, the folders open in its
/// Files list, when a window last opened it, and its Viewer's pinned tabs. `ProjectStates` makes one per project and saves each change
/// as it is made. Reading the pinned tabs inside `keepCurrent` follows their changes.
@MainActor @Observable
public final class ProjectState {
  /// The Files list shows only the files with uncommitted changes.
  public var changedFilesOnly: Bool { didSet { save() } }
  /// The level of the project's conversations that have none of their own.
  public var transcriptLevel: TranscriptLevel { didSet { save() } }
  /// The paths of the folders open in the Files list, which reads them as it lists and does not follow them.
  @ObservationIgnored public var expandedFolders: Set<String> { didSet { save() } }
  /// When a window last opened the project, for Open Recent.
  @ObservationIgnored public var openedAt: Date? { didSet { save() } }
  /// The `.tab` links in order, each where its tab was when pinned.
  @ObservationIgnored private var storedTabs: [ItemLink]

  /// A project's state as saved, leaving out what is at its default.
  struct Saved: Codable, Equatable {
    var changedFilesOnly: Bool?
    var transcriptLevel: TranscriptLevel?
    var expandedFolders: [String]?
    var openedAt: Date?
    var pinnedTabs: [ItemLink]?
  }

  /// The project folder's standardized path.
  @ObservationIgnored public let path: String
  @ObservationIgnored private weak var states: ProjectStates?
  /// The save of the plain properties' changes, at the end of the main actor's turn.
  @ObservationIgnored private var pendingSave: Task<Void, Never>?

  fileprivate init(path: String, saved: Saved, states: ProjectStates) {
    self.path = path
    self.states = states
    changedFilesOnly = saved.changedFilesOnly ?? false
    transcriptLevel = saved.transcriptLevel ?? .normal
    expandedFolders = Set(saved.expandedFolders ?? [])
    openedAt = saved.openedAt
    storedTabs = saved.pinnedTabs ?? []
  }

  // MARK: Pinned tabs

  /// The `.tab` links in order. They never move or go missing as file-backed links do.
  public var pinnedTabs: [ItemLink] {
    access(keyPath: \.pinnedTabs)
    return storedTabs
  }

  /// Keeps the new pinned tabs, `.tab` links, only once they are saved, and logs a failed save.
  public func setPinnedTabs(_ tabs: [ItemLink]) {
    guard tabs != storedTabs else { return }

    let current = storedTabs
    withMutation(keyPath: \.pinnedTabs) {
      storedTabs = tabs

      do {
        try states?.save(saved, for: path)
      } catch {
        storedTabs = current
        log.error("Could not save \(self.path, privacy: .public)'s pinned tabs: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  // MARK: Storage

  private var saved: Saved {
    Saved(changedFilesOnly: changedFilesOnly ? true : nil, transcriptLevel: transcriptLevel == .normal ? nil : transcriptLevel, expandedFolders: expandedFolders.isEmpty ? nil : expandedFolders.sorted(), openedAt: openedAt, pinnedTabs: storedTabs.isEmpty ? nil : storedTabs)
  }

  /// Saves a change already made at the end of the main actor's turn, so a run of changes, such as a tree opening folder by folder,
  /// writes once. A change stays in memory when the save fails.
  private func save() {
    guard pendingSave == nil else { return }

    pendingSave = Task { [weak self] in
      guard let self else { return }

      pendingSave = nil

      do {
        try states?.save(saved, for: path)
      } catch {
        log.error("Could not save \(self.path, privacy: .public)'s state: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  fileprivate func flush() async { await pendingSave?.value }
}

/// Every project's `ProjectState`, by its standardized path, in `project-state.json` beside the workspace's records. Callers get a
/// project's state here, so all its windows share one.
@MainActor
public final class ProjectStates {
  private var stored: StoredValue<[String: ProjectState.Saved]>
  private var states: [String: ProjectState] = [:]

  /// The file's read error, which blocks every save.
  public var readError: (any Error)? { stored.readError }
  /// The location of `project-state.json`.
  public var url: URL { stored.file.url }

  /// Reads `project-state.json` in `directory`.
  public init(directory: URL) { stored = StoredValue(StoreFile(directory.appending(path: "project-state.json"), format: .jsonISO8601), default: [:]) }

  /// The one state of the project folder `project`, made on first use.
  public func state(of project: URL) -> ProjectState {
    let path = project.standardizedFileURL.path
    if let state = states[path] { return state }

    let state = ProjectState(path: path, saved: stored.value[path] ?? ProjectState.Saved(), states: self)
    states[path] = state
    return state
  }

  /// When a window last opened each project, by standardized path.
  public var openedDates: [String: Date] { stored.value.compactMapValues(\.openedAt) }

  /// Writes the changes waiting for the end of the main actor's turn, as the app quits.
  public func flush() async {
    for state in states.values { await state.flush() }
  }

  fileprivate func save(_ saved: ProjectState.Saved, for path: String) throws {
    let kept = saved == ProjectState.Saved() ? nil : saved
    guard stored.value[path] != kept else { return }

    var proposed = stored.value
    proposed[path] = kept
    try stored.save(proposed)
  }
}

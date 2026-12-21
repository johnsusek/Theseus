import Foundation
import Observation
import TheseusStorage

extension TranscriptLevel: Codable {}

/// What a project keeps across launches, shared by its windows: its sidebar filter and transcript level, the folders open in its
/// Files list, and when a window last opened it. `ProjectStates` makes one per project and saves each change as it is made.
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

  /// A project's state as saved, leaving out what is at its default.
  struct Saved: Codable, Equatable {
    var changedFilesOnly: Bool?
    var transcriptLevel: TranscriptLevel?
    var expandedFolders: [String]?
    var openedAt: Date?
  }

  @ObservationIgnored private let path: String
  @ObservationIgnored private unowned let states: ProjectStates

  fileprivate init(path: String, saved: Saved, states: ProjectStates) {
    self.path = path
    self.states = states
    changedFilesOnly = saved.changedFilesOnly ?? false
    transcriptLevel = saved.transcriptLevel ?? .normal
    expandedFolders = Set(saved.expandedFolders ?? [])
    openedAt = saved.openedAt
  }

  private func save() {
    let saved = Saved(changedFilesOnly: changedFilesOnly ? true : nil, transcriptLevel: transcriptLevel == .normal ? nil : transcriptLevel, expandedFolders: expandedFolders.isEmpty ? nil : expandedFolders.sorted(), openedAt: openedAt)
    states.save(saved, for: path)
  }
}

/// Every project's `ProjectState`, by its standardized path, in `project-state.json` beside the workspace's records. Callers get a
/// project's state here, so all its windows share one.
@MainActor
public final class ProjectStates {
  private var stored: StoredValue<[String: ProjectState.Saved]>
  private var states: [String: ProjectState] = [:]

  public init(directory: URL) { stored = StoredValue(StoreFile(directory.appending(path: "project-state.json"), format: .jsonISO8601), default: [:]) }

  public func state(of project: URL) -> ProjectState {
    let path = project.standardizedFileURL.path
    if let state = states[path] { return state }

    let state = ProjectState(path: path, saved: stored.value[path] ?? ProjectState.Saved(), states: self)
    states[path] = state
    return state
  }

  /// When a window last opened each project, by standardized path.
  public var openedDates: [String: Date] { stored.value.compactMapValues(\.openedAt) }

  /// Logs a failed save, which leaves the file as it was.
  fileprivate func save(_ saved: ProjectState.Saved, for path: String) {
    let kept = saved == ProjectState.Saved() ? nil : saved
    guard stored.value[path] != kept else { return }

    var proposed = stored.value
    proposed[path] = kept

    do {
      try stored.save(proposed)
    } catch {
      log.error("Could not save \(path, privacy: .public)'s state to \(self.stored.file.url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
  }
}

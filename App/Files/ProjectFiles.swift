import ClaudeWorkspace
import Foundation
import Observation
import TheseusCore
import Triggers

struct ProjectTrigger: Equatable, Sendable {
  let path: String
  let contents: Result<Contents, TriggerFile.Problem>
  var file: TriggerFile? { if case .success(let read) = contents { read.file } else { nil } }
  var name: String { file?.name ?? URL(filePath: path).deletingPathExtension().lastPathComponent }

  struct Contents: Equatable, Sendable {
    let file: TriggerFile
    let hash: String
  }

  init(_ url: URL) {
    path = url.path

    do {
      let read = try TriggerFile.read(url)
      contents = .success(Contents(file: read.file, hash: read.hash))
    } catch let problem as TriggerFile.Problem {
      contents = .failure(problem)
    } catch {
      contents = .failure(.unreadable)
    }
  }
}

/// The file discoveries shared by a project's sidebars and Spotlight. Nil means the first scan is pending.
///
/// Only a project with a window follows its files live, since FSEvents gives a process 512 streams and the workspace can hold
/// hundreds of projects. Any other project lists what its last `scan(stamp:)` found.
@MainActor @Observable
final class ProjectFiles {
  let project: URL
  private let notes: ProjectNotes?
  private let discovery: ArtifactDiscovery
  private(set) var artifacts: [LocalArtifact]?
  private(set) var triggers: [ProjectTrigger]?
  @ObservationIgnored private var watches: [Task<Void, Never>] = []
  @ObservationIgnored private var scannedFor: Date?
  /// The project's notes folder once it has one, which artifacts can live in as they do in the project.
  var notesFolder: URL? {
    do {
      return try notes?.existingFolder(for: project)
    } catch {
      log.error("Notes folder of \(self.project.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  init(project: URL, notes: ProjectNotes?) {
    self.project = project
    self.notes = notes
    discovery = ArtifactDiscovery(project: project)
  }

  isolated deinit {
    watches.forEach { $0.cancel() }
  }

  func setWatched(_ watched: Bool) {
    guard watched == watches.isEmpty else { return }

    watches.forEach { $0.cancel() }
    watches = []
    guard watched else { return }

    let project = project
    watches = [
      Task(priority: .utility) { [weak self] in
        for await _ in artifactChanges(in: project) { await self?.scanArtifacts() }
      },
      Task(priority: .utility) { [weak self] in
        for await _ in treeChanges(in: project, matching: TriggerFile.folder(in: project)) { await self?.scanTriggers() }
      }
    ]
    // A project's window makes its notes folder before the project is watched.
    guard let notesFolder else { return }

    watches.append(Task(priority: .utility) { [weak self] in
      for await _ in artifactChanges(in: notesFolder) { await self?.scanArtifacts() }
    })
  }

  /// Scans an unwatched project again when `stamp`, the last time one of its sessions changed, is new.
  func scan(stamp: Date) {
    guard watches.isEmpty, scannedFor != stamp else { return }

    scannedFor = stamp
    Task(priority: .utility) {
      await scanArtifacts()
      await scanTriggers()
    }
  }

  private func scanArtifacts() async {
    let found = await discovery.scan(notes: notesFolder)

    if artifacts != found { artifacts = found }
  }

  private func scanTriggers() async {
    let project = project
    let found = await Task.detached { TriggerFile.files(in: project).map(ProjectTrigger.init) }.value

    if triggers != found { triggers = found }
  }
}

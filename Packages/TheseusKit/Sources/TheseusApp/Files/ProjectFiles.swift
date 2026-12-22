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
  private let discovery: ArtifactDiscovery
  /// The folders added to the project, which the Files sidebar lists above it and artifacts can live in as they do in the project.
  private(set) var folders: [URL]
  private(set) var artifacts: [LocalArtifact]?
  private(set) var triggers: [ProjectTrigger]?
  @ObservationIgnored private var watches: [Task<Void, Never>] = []
  @ObservationIgnored private var folderWatches: [Task<Void, Never>] = []
  @ObservationIgnored private var scannedFor: Date?

  init(project: URL) {
    self.project = project
    discovery = ArtifactDiscovery(project: project)
    folders = ProjectFolders.folders(of: project)
  }

  isolated deinit {
    (watches + folderWatches).forEach { $0.cancel() }
  }

  func setWatched(_ watched: Bool) {
    guard watched == watches.isEmpty else { return }

    (watches + folderWatches).forEach { $0.cancel() }
    watches = []
    folderWatches = []
    guard watched else { return }

    let project = project
    watches = [
      Task(priority: .utility) { [weak self] in
        for await _ in artifactChanges(in: project) { await self?.scanArtifacts() }
      },
      Task(priority: .utility) { [weak self] in
        for await _ in treeChanges(in: project, matching: TriggerFile.folder(in: project)) { await self?.scanTriggers() }
      },
      // `claude` in a terminal adds folders too, with /add-dir.
      Task(priority: .utility) { [weak self] in
        for await _ in treeChanges(in: project, matching: ProjectFolders.settings(of: project).deletingLastPathComponent()) {
          if self?.readFolders() == true { await self?.scanArtifacts() }
        }
      }
    ]
    watchFolders()
  }

  func add(_ folder: URL) async throws {
    try await ProjectFolders.add(folder, to: project)

    if readFolders() { await scanArtifacts() }
  }

  /// Takes the folder out of the project; its files stay where they are.
  func remove(_ folder: URL) async throws {
    try await ProjectFolders.remove(folder, from: project)

    if readFolders() { await scanArtifacts() }
  }

  /// Reads the added folders again, following each one while the project is watched. True when they changed.
  private func readFolders() -> Bool {
    let read = ProjectFolders.folders(of: project)
    guard read != folders else { return false }

    folders = read

    if !watches.isEmpty { watchFolders() }

    return true
  }

  private func watchFolders() {
    folderWatches.forEach { $0.cancel() }
    folderWatches = folders.map { folder in
      Task(priority: .utility) { [weak self] in
        for await _ in artifactChanges(in: folder) { await self?.scanArtifacts() }
      }
    }
  }

  /// Scans an unwatched project again when `stamp`, the last time one of its sessions changed, is new.
  func scan(stamp: Date) {
    guard watches.isEmpty, scannedFor != stamp else { return }

    scannedFor = stamp
    _ = readFolders()
    Task(priority: .utility) {
      await scanArtifacts()
      await scanTriggers()
    }
  }

  private func scanArtifacts() async {
    let found = await discovery.scan(folders: folders)

    if artifacts != found { artifacts = found }
  }

  private func scanTriggers() async {
    let project = project
    let found = await Task.detached { TriggerFile.files(in: project).map(ProjectTrigger.init) }.value

    if triggers != found { triggers = found }
  }
}

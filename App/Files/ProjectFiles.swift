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
@MainActor @Observable
final class ProjectFiles {
  let project: URL
  private(set) var artifacts: [LocalArtifact]?
  private(set) var triggers: [ProjectTrigger]?
  @ObservationIgnored private var artifactWatch: Task<Void, Never>?
  @ObservationIgnored private var triggerWatch: Task<Void, Never>?

  init(project: URL) {
    self.project = project

    artifactWatch = Task(priority: .utility) { [weak self] in
      for await _ in artifactChanges(in: project) {
        let found = await Task.detached { findArtifacts(in: [project]) }.value
        guard let self, !Task.isCancelled else { return }

        if artifacts != found { artifacts = found }
      }
    }

    triggerWatch = Task(priority: .utility) { [weak self] in
      for await _ in treeChanges(in: project, matching: TriggerFile.folder(in: project)) {
        let found = await Task.detached { TriggerFile.files(in: project).map(ProjectTrigger.init) }.value
        guard let self, !Task.isCancelled else { return }

        if triggers != found { triggers = found }
      }
    }
  }

  isolated deinit {
    artifactWatch?.cancel()
    triggerWatch?.cancel()
  }
}

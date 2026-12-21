import Foundation
import Observation
import TheseusCore
import TheseusStorage

/// A project's sidebar filters and transcript level, shared by its windows and remembered across launches.
@MainActor @Observable
final class ProjectViewSettings {
  var changedFilesOnly = false { didSet { save() } }
  var transcriptLevel = TranscriptLevel.normal { didSet { save() } }
  @ObservationIgnored private let key: AppSettings.Key
  private static var projects: [String: ProjectViewSettings] = [:]

  static func of(_ project: URL) -> ProjectViewSettings {
    if let settings = projects[project.path] { return settings }

    let settings = ProjectViewSettings(project: project)
    projects[project.path] = settings
    return settings
  }

  private init(project: URL) {
    key = .projectView(path: project.path)
    let stored: [String: Any] = AppSettings.shared.read(key) ?? [:]
    changedFilesOnly = stored["changedFilesOnly"] as? Bool ?? false
    transcriptLevel = (stored["transcriptLevel"] as? Int).flatMap(TranscriptLevel.init) ?? .normal
  }

  private func save() { AppSettings.shared.write(["changedFilesOnly": changedFilesOnly, "transcriptLevel": transcriptLevel.rawValue], key) }
}

import AppIntents
import Foundation
import Triggers

/// An approved trigger, by its file's path, for Shortcuts and Spotlight.
struct TriggerEntity: AppEntity {
  static let typeDisplayRepresentation = TypeDisplayRepresentation(name: LocalizedStringResource("intent.trigger.type"))
  static let defaultQuery = TriggerQuery()

  var id: String
  var name: String
  var project: String

  var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)", subtitle: "\(project)") }

  /// Every approved trigger whose file still reads.
  static func approved() -> [TriggerEntity] {
    TriggerStore.standard.readRegistry().triggers.keys.sorted().compactMap { path in
      guard let file = try? TriggerFile.read(URL(filePath: path)).file else { return nil }

      return TriggerEntity(id: path, name: file.name, project: file.project.lastPathComponent)
    }
  }
}

struct TriggerQuery: EntityQuery {
  func entities(for identifiers: [String]) async throws -> [TriggerEntity] { TriggerEntity.approved().filter { identifiers.contains($0.id) } }

  func suggestedEntities() async throws -> [TriggerEntity] { TriggerEntity.approved() }
}

/// Asks the agent to run a trigger now; Theseus need not stay open for the run.
struct RunTriggerIntent: AppIntent {
  static let title = LocalizedStringResource("intent.runTrigger.title")
  static let openAppWhenRun = false

  @Parameter(title: LocalizedStringResource("intent.runTrigger.trigger"))
  var trigger: TriggerEntity

  func perform() async throws -> some IntentResult {
    try TriggerStore.standard.requestRun(trigger.id)
    return .result()
  }
}

import ClaudeEngine
import ClaudeWorkspace
import Foundation
import TheseusCore
@_spi(Host) import TheseusExtensionKit

/// The app server's data tools: a JavaScript function body over a collection's records, run by `DataScript` in a sandbox, that answers
/// a question about all of them or changes many at once.
extension AppTools {
  private static func dataProperties(_ script: String) -> [String: JSONValue] {
    ["collection": ["type": "string", "description": "The collection's folder name, such as items."], "script": ["type": "string", "description": .string(script)]]
  }

  static func dataTools(for session: Session, in folder: URL, services: AppServices) -> [HostTool] {
    let query = hostTool("query_data", "Runs a JavaScript function body over a collection's records in a sandbox with no files or network for at most 10 seconds and replies with what it returns as JSON.", dataProperties("The body of a function taking records, the collection's records sorted by id, each with its id; what it returns is the reply, up to 100 KB."), for: session) { call, _ in
      let arguments = try AppDataTools.arguments(call.arguments)
      let collection = try await read(arguments.collection, in: folder)
      let result = try await DataScript.query(arguments.script, over: collection.records)

      return HostToolResult(([result] + skipped(collection)).joined(separator: "\n\n"))
    }

    let update = hostTool("update_data", "Runs a JavaScript function body on each of a collection's records in a sandbox, writes every change as one batch, and replies with the counts and what the app's collections hold.", dataProperties("The body of a function taking record, one record with its id, that returns the changed record, null to delete it, or nothing to keep it; it may not change the id."), for: session) { [weak services] call, _ in
      guard let services else { throw ToolFailure("Theseus is quitting.") }

      let arguments = try AppDataTools.arguments(call.arguments)
      let collection = try await read(arguments.collection, in: folder)
      let result = try await DataScript.update(arguments.script, over: collection.records)
      let batch = try AppDataTools.batch(result, in: collection, named: arguments.collection)

      if !batch.changes.isEmpty {
        try await services.extensionLoader.saveBatch(batch.changes, replacing: batch.expected, in: folder)
        await services.extensionLoader.resendData(folder)
      }

      let counts = "\(arguments.collection): \(result.changed.count) changed, \(result.deleted.count) deleted, \(result.unchanged) unchanged."

      return HostToolResult(([counts] + skipped(collection) + [try await collectionsReport(folder, services: services)]).joined(separator: "\n\n"))
    }

    return [query, update]
  }

  /// Thousands of record files read off the main actor.
  private static func read(_ collection: String, in folder: URL) async throws -> AppDataTools.Collection {
    try await Task.detached { try AppDataTools.read(collection, in: folder) }.value
  }

  private static func skipped(_ collection: AppDataTools.Collection) -> [String] {
    guard !collection.unreadable.isEmpty else { return [] }

    let named = collection.unreadable.prefix(10).joined(separator: ", ")

    return ["\(collection.unreadable.count) record files hold no JSON object, so the script did not see them and nothing wrote over them: \(named)"]
  }

  /// What the running app's collections hold, from its load report, once its newest build has settled.
  static func collectionsReport(_ folder: URL, services: AppServices) async throws -> String {
    let loader = services.extensionLoader
    guard loader.isAppConnected(folder), let loaded = loader.loadedExtension(at: ExtensionRegistry.key(for: folder)) else { return "The app is not running, so there is no report of its collections; call build to open it." }

    // Built even during a turn, so a record type changed with the records reports on the new type.
    return try await loader.withSettled(loaded, evenIfHeld: true) { _ in describe(try await loader.loadReport(of: folder)) ?? "The app's windows have read no collection yet." }
  }

  static func describe(_ report: ArtifactLoadReport) -> String? {
    guard !report.collections.isEmpty else { return nil }

    return "Collections the windows read:\n" + report.collections.map { "- \($0.summary)" }.joined(separator: "\n")
  }
}

import ClaudeEngine
import Foundation

/// The plain parts of the applet server's `query_data` and `update_data`: their arguments, a collection's records as the scripts take
/// them, and the batch an update writes. Running the scripts is `DataScript`'s job, writing the batch the data store's.
public enum AppletDataTools {
  /// The most UTF-8 bytes a script may hold, 100 KB.
  public static let scriptLimit = 100 << 10

  /// The checked arguments of a `query_data` or `update_data` call.
  public struct Arguments: Equatable, Sendable {
    /// The collection's name.
    public var collection: String
    /// The body of the JavaScript function to run.
    public var script: String
  }

  /// A collection's records, sorted by id, each with `id` set from its file's name as the kit sets it.
  public struct Collection: Equatable, Sendable {
    /// The readable records, each a JSON object.
    public var records: [JSONValue] = []
    /// Each record's file as it was read, by data name, which a batch expects to find unchanged.
    public var files: [String: Data] = [:]
    /// The record files that hold no JSON object, which no script sees and nothing writes over.
    public var unreadable: [String] = []
  }

  /// The changes an update writes as one batch, by data name (nil removes the record), and the bytes each file has to hold until then.
  public struct Batch: Equatable, Sendable {
    /// Each record file's new bytes by data name; nil removes the file.
    public var changes: [String: Data?] = [:]
    /// Each record file's bytes as read by data name; nil for a file that did not exist.
    public var expected: [String: Data?] = [:]
  }

  /// Checks a call's input: a valid collection name and a non-empty script within ``scriptLimit``. Throws a failure that says what is
  /// wrong.
  public static func arguments(_ input: JSONValue) throws -> Arguments {
    guard let collection = input["collection"]?.string, !collection.isEmpty else { throw ToolFailure("collection is required: the name of a collection folder, such as items.") }
    guard ArtifactRoutes.isCollection(collection) else { throw ToolFailure("\(collection) is not a collection name: lowercase letters, digits, - and _, at most 64 characters, and not attachments.") }
    guard let script = input["script"]?.string, !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ToolFailure("script is required: the body of a JavaScript function.") }
    guard script.utf8.count <= scriptLimit else { throw ToolFailure("The script is over \(scriptLimit >> 10) KB.") }

    return Arguments(collection: collection, script: script)
  }

  /// Reads each record as the data store does, so a record past the applet's limits, or reached through a link, is unreadable here too.
  public static func read(_ collection: String, in folder: URL) throws -> Collection {
    let directory = ArtifactRoutes.dataFolder(of: folder).appending(path: collection, directoryHint: .isDirectory)
    let names: [String]

    do {
      try ArtifactRoutes.checkDataFolder(in: folder)
      names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    } catch CocoaError.fileReadNoSuchFile {
      throw ToolFailure("The applet has no collection \(collection): there is no folder \(ArtifactRoutes.dataFolderName)/\(collection)/.")
    }

    var read = Collection()

    let records = names.map { "\(collection)/\($0)" }.compactMap { path in ArtifactRoutes.record(path).map { (path, $0.id) } }.sorted { $0.0 < $1.0 }

    for (path, id) in records.prefix(ArtifactDataLimits.of(folder).records) {
      do {
        guard let data = try ArtifactRoutes.readData(path, in: folder) else { continue }
        guard case .object(var fields) = try JSONDecoder().decode(JSONValue.self, from: data) else { throw CocoaError(.coderReadCorrupt) }

        fields["id"] = .string(id)
        read.records.append(.object(fields))
        read.files[path] = data
      } catch {
        read.unreadable.append(path)
      }
    }

    return read
  }

  /// The files `update` writes in `collection`: each changed record encoded as the kit writes records, and a removal for each deleted
  /// one. A record over the limit refuses the whole batch.
  public static func batch(_ update: DataScript.Update, in collection: Collection, named name: String, limits: ArtifactDataLimits = .appletLibrary) throws -> Batch {
    let encoder = JSONEncoder()
    var batch = Batch()

    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]

    for record in update.changed {
      guard let id = record["id"]?.string else { throw ToolFailure("A changed record has no id.") }

      let path = "\(name)/\(id).json"
      let data = try encoder.encode(record)

      guard data.count <= limits.record else { throw ToolFailure("\(path) would be larger than \(limits.record.formatted(.byteCount(style: .memory))), so nothing was written.") }

      batch.changes[path] = .some(data)
      batch.expected[path] = .some(collection.files[path])
    }

    for id in update.deleted {
      let path = "\(name)/\(id).json"

      batch.changes[path] = .some(nil)
      batch.expected[path] = .some(collection.files[path])
    }

    return batch
  }
}

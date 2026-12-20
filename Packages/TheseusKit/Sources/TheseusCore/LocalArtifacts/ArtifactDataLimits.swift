import Foundation

/// What an artifact's data files may grow to. An app in the library keeps records smaller but has no cap on its data as a whole, so its
/// collections can hold far more than the 10 MB other artifacts may keep.
public struct ArtifactDataLimits: Equatable, Sendable {
  /// The largest data file at the top of the folder.
  public var file = 1 << 20
  /// The largest record.
  public var record: Int
  /// The most records one collection holds.
  public var records = 50_000
  /// All the data files together, nil for no cap.
  public var folder: Int?

  public static let artifact = ArtifactDataLimits(record: 1 << 20, folder: 10 << 20)
  public static let app = ArtifactDataLimits(record: 256 << 10, folder: nil)

  public static func of(_ folder: URL) -> ArtifactDataLimits { LocalArtifacts.isInLibrary(folder) ? .app : .artifact }

  /// Throws why `data` may not become the data file `name` beside `files`, the folder's data files as they are.
  public func check(_ name: String, _ data: Data, among files: [String: Data]) throws {
    let record = ArtifactRoutes.record(name)
    let limit = record == nil ? file : self.record
    guard data.count <= limit else { throw ToolFailure("it is larger than \(limit.formatted(.byteCount(style: .memory)))") }

    if let record, files[name] == nil {
      let prefix = record.collection + "/"
      guard files.keys.count(where: { $0.hasPrefix(prefix) }) < records else { throw ToolFailure("\(record.collection) already holds \(records.formatted()) records") }
    }

    guard let folder else { return }

    let others = files.reduce(0) { total, entry in total + (entry.key == name ? 0 : entry.value.count) }
    guard others + data.count <= folder else { throw ToolFailure("the artifact's data files would pass \(folder.formatted(.byteCount(style: .memory)))") }
  }
}

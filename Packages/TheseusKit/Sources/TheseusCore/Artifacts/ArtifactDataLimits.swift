import Foundation

/// What an artifact's data files may grow to. An applet in the applet library keeps records smaller but has no cap on its data as a whole, so its
/// collections can hold far more than the 10 MB other artifacts may keep.
public struct ArtifactDataLimits: Equatable, Sendable {
  /// The largest data file outside a collection.
  public var file = ArtifactRoutes.fileLimit
  /// The largest record.
  public var record: Int
  /// The most records one collection holds.
  public var records = 50_000
  /// All the data files together, nil for no cap.
  public var folder: Int?

  /// The limits for an artifact in a project: records as large as a data file, and a cap on the folder.
  public static let artifact = ArtifactDataLimits(record: ArtifactRoutes.fileLimit, folder: ArtifactRoutes.folderLimit)
  /// The limits for an applet in the applet library: records up to 256 KB and no cap on the folder.
  public static let appletLibrary = ArtifactDataLimits(record: 256 << 10, folder: nil)

  /// The limits for the artifact in `folder`, by whether it is in the applet library.
  public static func of(_ folder: URL) -> ArtifactDataLimits { Library.isInAppletLibrary(folder) ? .appletLibrary : .artifact }

  /// The largest the data file `name` may be: a record's limit or a data file's.
  public func limit(for name: String) -> Int { ArtifactRoutes.record(name) == nil ? file : record }

  /// Throws why `data` may not become the data file `name` beside `files`, the folder's data files as they are.
  public func check(_ name: String, _ data: Data, among files: [String: Data]) throws {
    let limit = limit(for: name)
    guard data.count <= limit else { throw ToolFailure("it is larger than \(limit.formatted(.byteCount(style: .memory)))") }

    if let record = ArtifactRoutes.record(name), files[name] == nil {
      let prefix = record.collection + "/"
      guard files.keys.count(where: { $0.hasPrefix(prefix) }) < records else { throw ToolFailure("\(record.collection) already holds \(records.formatted()) records") }
    }

    guard let folder else { return }

    let others = files.reduce(0) { total, entry in total + (entry.key == name ? 0 : entry.value.count) }
    guard others + data.count <= folder else { throw ToolFailure("the artifact's data files would pass \(folder.formatted(.byteCount(style: .memory)))") }
  }
}

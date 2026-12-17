import CryptoKit
import Foundation

/// A folder on disk shown in the app at `artifact://<id>/`. Its `artifact.webmanifest`, a W3C web app manifest, names it.
public struct LocalArtifact: Codable, Equatable, Sendable {
  public struct Manifest: Codable, Equatable, Sendable {
    public var name: String
  }

  /// What a folder holds for the app to show.
  public enum Content: Equatable, Sendable {
    /// An `index.html`, shown as a web page.
    case web
    /// Swift files, compiled and run in a helper process.
    case native
    /// Both, which the app cannot choose between.
    case both
  }

  public static let scheme = "artifact"
  static let manifestFilename = "artifact.webmanifest"

  public var folder: URL
  public var manifest: Manifest

  /// A hash of the folder's path, so each artifact is its own origin and keeps its address across launches.
  public var id: String { Self.id(for: folder) }
  public var url: URL { URL(string: "\(Self.scheme)://\(id)/")! }

  public static func id(for folder: URL) -> String { SHA256.hash(data: Data(folder.standardizedFileURL.path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined() }

  public static func manifestFile(in folder: URL) -> URL { folder.appending(path: manifestFilename) }

  /// Nil for a folder with neither an `index.html` nor Swift files.
  public static func content(of folder: URL) -> Content? {
    let hasPage = FileManager.default.fileExists(atPath: folder.appending(path: "index.html").path)
    let hasSwift = !NativeArtifactSources.files(in: folder, limit: 1).isEmpty

    if hasPage { return hasSwift ? .both : .web }

    return hasSwift ? .native : nil
  }

  public static func read(_ folder: URL) throws -> LocalArtifact {
    let data = try Data(contentsOf: manifestFile(in: folder))
    return LocalArtifact(folder: folder, manifest: try JSONDecoder().decode(Manifest.self, from: data))
  }

  /// Reads the folder's manifest, or writes one named after the folder.
  public static func adopt(_ folder: URL) throws -> LocalArtifact {
    if FileManager.default.fileExists(atPath: manifestFile(in: folder).path) { return try read(folder) }

    guard content(of: folder) != nil else { throw ToolFailure("\(folder.path) has no index.html and no Swift files.") }

    let artifact = LocalArtifact(folder: folder, manifest: Manifest(name: folder.lastPathComponent))
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(artifact.manifest).write(to: manifestFile(in: folder), options: .atomic)
    return artifact
  }
}

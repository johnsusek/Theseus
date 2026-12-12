import Foundation

/// A folder on disk served on its own localhost port. Its `artifact.json` names it and holds the port, so the address stays the same
/// across launches and in Safari.
public struct LocalArtifact: Codable, Equatable, Sendable {
  public struct Manifest: Codable, Equatable, Sendable {
    public var name: String
    public var port: Int
  }

  public var folder: URL
  public var manifest: Manifest

  public var url: URL { URL(string: "http://localhost:\(manifest.port)/")! }

  public static func manifestFile(in folder: URL) -> URL { folder.appending(path: "artifact.json") }

  public static func read(_ folder: URL) throws -> LocalArtifact {
    let data = try Data(contentsOf: manifestFile(in: folder))
    return LocalArtifact(folder: folder, manifest: try JSONDecoder().decode(Manifest.self, from: data))
  }

  /// Reads the folder's manifest, or writes one named after the folder with a port no other artifact uses.
  public static func adopt(_ folder: URL, taken: Set<Int>) throws -> LocalArtifact {
    if FileManager.default.fileExists(atPath: manifestFile(in: folder).path) { return try read(folder) }

    guard FileManager.default.fileExists(atPath: folder.appending(path: "index.html").path) else { throw ToolFailure("\(folder.path) has no index.html.") }

    var port = PreviewServers.freePort()

    while let found = port, taken.contains(found) { port = PreviewServers.freePort() }

    guard let port else { throw ToolFailure("No free port for \(folder.path).") }

    let artifact = LocalArtifact(folder: folder, manifest: Manifest(name: folder.lastPathComponent, port: port))
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(artifact.manifest).write(to: manifestFile(in: folder), options: .atomic)
    return artifact
  }
}

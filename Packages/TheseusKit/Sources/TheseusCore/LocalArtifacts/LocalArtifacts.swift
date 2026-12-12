import Foundation

/// The registered artifact folders and their servers, which run while Theseus does. A folder that has gone missing or whose port is
/// taken is reported in the log and left registered, so it serves again once fixed.
@MainActor
public final class LocalArtifacts {
  private let defaultsKey = "localArtifactFolders"
  public private(set) var servers: [ArtifactServer] = []

  private var folders: [String] {
    get { UserDefaults.standard.stringArray(forKey: defaultsKey) ?? [] }
    set { UserDefaults.standard.set(newValue, forKey: defaultsKey) }
  }

  public func startAll() {
    for path in folders {
      do {
        try serve(try LocalArtifact.read(URL(filePath: path, directoryHint: .isDirectory)))
      } catch {
        log.error("Local artifact at \(path, privacy: .public) did not start: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  /// Registers a folder, writing its manifest when it has none, and serves it if it is not served yet.
  public func open(_ folder: URL) throws -> LocalArtifact {
    let folder = folder.standardizedFileURL

    if let server = servers.first(where: { $0.artifact.folder.path == folder.path }) { return server.artifact }

    let artifact = try LocalArtifact.adopt(folder, taken: Set(servers.map(\.artifact.manifest.port)))

    if let clash = servers.first(where: { $0.artifact.manifest.port == artifact.manifest.port }) {
      throw ToolFailure("\(clash.artifact.folder.path) already uses port \(artifact.manifest.port). Change the port in \(LocalArtifact.manifestFile(in: folder).path).")
    }

    try serve(artifact)

    if !folders.contains(folder.path) { folders.append(folder.path) }

    return artifact
  }

  private func serve(_ artifact: LocalArtifact) throws {
    let server = ArtifactServer(artifact)
    try server.start()
    servers.append(server)
  }

  public init() {}
}

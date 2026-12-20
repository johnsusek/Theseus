import Foundation

/// Keep as App: a native artifact in a project becomes a library app by moving its folder, so one copy exists.
public enum KeepAsApp {
  /// Whether the command is offered for `folder`: a local native artifact with a manifest, strictly inside `project`, that is neither
  /// in the library nor shared.
  public static func isOffered(_ folder: URL, project: URL, isShared: Bool) -> Bool {
    let folder = folder.standardizedFileURL

    guard !isShared, !LocalArtifacts.isInLibrary(folder), folder.path.hasPrefix(project.standardizedFileURL.path + "/") else { return false }

    return FileManager.default.fileExists(atPath: LocalArtifact.manifestFile(in: folder).path) && LocalArtifact.isNative(folder)
  }

  /// Moves `folder` to `<library>/<id>/app`, where the id is a slug of the artifact's name with a number on a clash, and returns the new
  /// folder. Nothing is left at the old path, and a failed move leaves no empty entry behind.
  public static func move(_ folder: URL, into library: URL = LocalArtifacts.library) throws -> URL {
    let name = try LocalArtifact.read(folder.standardizedFileURL).manifest.name
    let id = AppBundle.slug(name) { FileManager.default.fileExists(atPath: library.appending(path: $0).path) }
    let entry = library.appending(path: id, directoryHint: .isDirectory)
    let kept = entry.appending(path: "app", directoryHint: .isDirectory)

    try FileManager.default.createDirectory(at: entry, withIntermediateDirectories: true)

    do {
      try FileManager.default.moveItem(at: folder.standardizedFileURL, to: kept)
    } catch {
      do {
        try FileManager.default.removeItem(at: entry)
      } catch let cleanupError {
        throw ToolFailure("\(error.localizedDescription) \(cleanupError.localizedDescription)")
      }

      throw error
    }

    return kept.standardizedFileURL
  }
}

/// The conversation that last ran `show_artifact` on each folder, recorded when the tool runs, since a transcript holds that only as a
/// tool call to find again by reading every conversation. Kept across launches.
public final class ShownArtifacts {
  private let defaults: UserDefaults
  private let key = "shownArtifactSessions"

  public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

  public func record(_ folder: URL, session: String) {
    var sessions = all

    sessions[folder.standardizedFileURL.path] = session
    defaults.set(sessions, forKey: key)
  }

  /// The id of the conversation that last showed `folder`.
  public func session(for folder: URL) -> String? { all[folder.standardizedFileURL.path] }

  public func forget(_ folder: URL) {
    var sessions = all

    sessions[folder.standardizedFileURL.path] = nil
    defaults.set(sessions, forKey: key)
  }

  private var all: [String: String] { defaults.dictionary(forKey: key) as? [String: String] ?? [:] }
}

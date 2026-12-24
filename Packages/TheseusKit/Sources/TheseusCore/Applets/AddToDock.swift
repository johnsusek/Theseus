import Foundation

/// Add to Dock: an applet gets a bundle of its own. One in a project becomes a library applet first by moving its folder, so one copy exists.
public enum AddToDock {
  /// Whether the command is offered for `folder`: an applet the user vouched for, with a manifest, that is a library entry with no
  /// bundle yet or strictly inside `project`.
  public static func isOffered(_ folder: URL, project: URL, isVouched: Bool, library: URL = LocalArtifacts.library) -> Bool {
    let folder = folder.standardizedFileURL

    guard isVouched, LocalArtifact.isApplet(folder) else { return false }

    if folder.deletingLastPathComponent().deletingLastPathComponent() == library.standardizedFileURL {
      return !FileManager.default.fileExists(atPath: AppletBundle.recordFile(in: AppletBundle.entry(of: folder)).path)
    }

    return !LocalArtifacts.isInLibrary(folder) && folder.path.hasPrefix(project.standardizedFileURL.path + "/")
  }

  /// Moves `folder` to `<library>/<id>/applet`, where the id is a slug of the applet's name with a number on a clash, and returns the new
  /// folder. Nothing is left at the old path, and a failed move leaves no empty entry behind.
  public static func move(_ folder: URL, into library: URL = LocalArtifacts.library) throws -> URL {
    let name = try LocalArtifact.read(folder.standardizedFileURL).manifest.name
    let id = AppletBundle.slug(name) { FileManager.default.fileExists(atPath: library.appending(path: $0).path) }
    let entry = library.appending(path: id, directoryHint: .isDirectory)
    let kept = entry.appending(path: "applet", directoryHint: .isDirectory)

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

/// The conversation that last ran `show_applet` on each folder, recorded when the tool runs, since a transcript holds that only as a
/// tool call to find again by reading every conversation. Kept across launches.
public final class ShownApplets {
  private let defaults: UserDefaults
  private let key = "shownAppletSessions"

  /// Keeps its records in `defaults`.
  public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

  /// Records `session` as the conversation that last showed `folder`.
  public func record(_ folder: URL, session: String) {
    var sessions = all

    sessions[folder.standardizedFileURL.path] = session
    defaults.set(sessions, forKey: key)
  }

  /// The id of the conversation that last showed `folder`.
  public func session(for folder: URL) -> String? { all[folder.standardizedFileURL.path] }

  /// Drops the record for `folder`.
  public func forget(_ folder: URL) {
    var sessions = all

    sessions[folder.standardizedFileURL.path] = nil
    defaults.set(sessions, forKey: key)
  }

  /// The ids of every conversation that last showed some folder.
  public var sessionIds: Set<String> { Set(all.values) }

  /// Drops the folders whose last showing conversation is one of `sessions`.
  public func forget(sessions: Set<String>) {
    let kept = all.filter { !sessions.contains($0.value) }
    guard kept.count != all.count else { return }

    defaults.set(kept, forKey: key)
  }

  private var all: [String: String] { defaults.dictionary(forKey: key) as? [String: String] ?? [:] }
}

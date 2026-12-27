import Foundation

/// The projects made by name alone. Each is a folder this app keeps in `Projects` in its records directory, named for the project, so
/// where a project's folder sits says whether it is one.
public struct FolderlessProjects: Sendable {
  /// Why a name can't be given to a new project.
  public enum NameProblem: Error, Equatable {
    /// Nothing but spaces.
    case empty
    /// Not usable as the name of one folder: it holds a slash, a colon or a line break, starts with a period, or is too long.
    case invalid
    /// A project has it already, or one so like it that the CLI would keep both projects' transcripts and memories in one folder.
    case taken
  }

  /// The folder the projects' folders are in, made with the first project.
  public let directory: URL

  /// The projects of the app that keeps its records in `recordsDirectory`.
  public init(recordsDirectory: URL) {
    directory = recordsDirectory.appending(path: "Projects", directoryHint: .isDirectory).standardizedFileURL
  }

  /// Whether `folder` is the folder of one of these projects, going by its path alone.
  public func contains(_ folder: URL) -> Bool { project(holding: folder)?.path == folder.standardizedFileURL.path }

  /// The project whose folder `file` is, or is somewhere in, going by its path alone.
  public func project(holding file: URL) -> URL? {
    let root = directory.pathComponents
    let parts = file.standardizedFileURL.pathComponents
    guard parts.count > root.count, Array(parts.prefix(root.count)) == root else { return nil }

    return directory.appending(path: parts[root.count], directoryHint: .isDirectory)
  }

  /// Whether Claude may launch in `folder`, a path with its symlinks resolved, without the user being asked to trust it: only the
  /// folder of one of these projects. One that is a symlink resolves to somewhere else, and so does every one when `Projects` itself is
  /// a symlink, so neither counts, and nor does a folder inside a project or one that is gone, whose launch the host refuses.
  func isTrusted(_ folder: URL) -> Bool {
    let root = directory.deletingLastPathComponent().resolvingSymlinksInPath().appending(path: directory.lastPathComponent)
    return folder.deletingLastPathComponent().path == root.path && FileManager.default.fileExists(atPath: folder.path)
  }

  /// The projects' folders on disk, none before the first is made.
  func folders() -> [URL] {
    do {
      return try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { !$0.hasPrefix(".") }.compactMap { name in
        let folder = directory.appending(path: name, directoryHint: .isDirectory)
        return try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true ? folder : nil
      }
    } catch CocoaError.fileReadNoSuchFile {
      return []
    } catch {
      log.error("Projects in \(directory.path, privacy: .public) not listed: \(error.localizedDescription, privacy: .public)")
      return []
    }
  }

  /// Makes the folder of a project called `name`, less the spaces around it. Throws a `NameProblem` for a name it can't have.
  func create(named name: String) throws -> URL {
    let name = name.trimmingCharacters(in: .whitespaces)
    guard !name.isEmpty else { throw NameProblem.empty }
    // The file system takes a name of up to 255 bytes.
    guard !name.hasPrefix("."), !name.contains(where: { "/:".contains($0) }), name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil, name.utf8.count <= 255 else { throw NameProblem.invalid }

    let folder = directory.appending(path: name, directoryHint: .isDirectory)
    let stored = ClaudePaths.projectFolderName(of: folder)
    // Matched without case, as the Mac's file system matches the CLI's folders.
    guard !folders().contains(where: { ClaudePaths.projectFolderName(of: $0).caseInsensitiveCompare(stored) == .orderedSame }) else { throw NameProblem.taken }

    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    } catch CocoaError.fileWriteFileExists {
      throw NameProblem.taken
    }

    return folder
  }
}

/// Why a project was not deleted, with nothing changed.
public enum ProjectDeletionError: Error, Equatable {
  /// A conversation of the project is working, waits for an answer, is starting or has background work.
  case running
  /// Another process has a conversation of the project open.
  case openElsewhere
}

import ClaudeWorkspace
import Foundation
import TheseusStorage

/// Whether `project` was made by name alone, so its folder is Theseus's own business and no path to it shows.
public func isFolderless(_ project: URL) -> Bool { folderlessProjects.contains(project) }

/// A file or folder's path as Theseus shows it: from the project's name down inside a project made by name alone, else the whole path,
/// with the home folder as `~` when `abbreviated`.
public func displayPath(_ path: String, abbreviated: Bool = true) -> String {
  pathFromName(path) ?? (abbreviated ? (path as NSString).abbreviatingWithTildeInPath : path)
}

/// `path` from the project's name down when it is inside a project made by name alone, else nil. The CLI names the folder it keeps a
/// project's memories in for the project's path, so a path in that folder reads from the project's name down too.
private func pathFromName(_ path: String) -> String? {
  // The hint spares a look at the disk for every row of a transcript.
  let file = URL(filePath: path, directoryHint: .notDirectory)
  let parts = file.standardizedFileURL.pathComponents

  if let project = folderlessProjects.project(holding: file) { return parts.dropFirst(project.pathComponents.count - 1).joined(separator: "/") }

  return parts.firstIndex { $0.hasPrefix(folderlessSlug) }.map { place in
    ([String(parts[place].dropFirst(folderlessSlug.count))] + parts.dropFirst(place + 1)).joined(separator: "/")
  }
}

/// A Viewer item's address as Theseus shows it: a path or a file URL inside a project made by name alone reads as `displayPath` has it.
public func displayAddress(_ address: String) -> String {
  if address.hasPrefix("/") { return displayPath(address, abbreviated: false) }

  guard let url = URL(string: address), url.isFileURL, !canReveal(url) else { return address }

  return displayPath(url.path)
}

/// Copy Path for a transcript row, or none inside a project made by name alone.
func copySource(path: String) -> CopySource? {
  canReveal(URL(filePath: path)) ? CopySource(title: String(localized: .transcriptCopyPath), text: path) : nil
}

/// The tip of a project's row: its folder's path, or none for a project made by name alone.
public func projectTip(_ project: URL, abbreviated: Bool = true) -> String? {
  isFolderless(project) ? nil : displayPath(project.path, abbreviated: abbreviated)
}

/// Whether Finder may show `file`: anything but the folder of a project made by name alone, the CLI's folder for one, and what is in them.
public func canReveal(_ file: URL) -> Bool { pathFromName(file.path) == nil }

private let folderlessProjects = FolderlessProjects(recordsDirectory: AppPaths.support)
/// How the CLI's folder for one of these projects starts, before the project's own name.
private let folderlessSlug = ClaudePaths.projectFolderName(of: folderlessProjects.directory) + "-"

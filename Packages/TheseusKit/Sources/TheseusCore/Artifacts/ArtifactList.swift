import CoreServices
import Foundation

/// Folders the search does not enter: dependencies and build output.
private let skippedFolders: Set = ["node_modules", "build", "DerivedData", "Pods", "vendor", "dist"]

/// The artifacts in `roots` and up to `depth` levels below them, found by their `artifact.webmanifest`, sorted by name. Hidden folders and
/// dependency and build folders are not searched. A manifest that does not decode is logged and left out.
public func findArtifacts(in roots: [URL], depth: Int = 3) -> [LocalArtifact] {
  readArtifacts(in: roots.flatMap { ArtifactFolders(in: $0, depth: depth).folders.map(\.url) })
}

/// Session activity can prompt a rescan when no window watches the project. Reuse its directory listing until the tree changes.
public actor ArtifactDiscovery {
  private let project: URL
  private var snapshot: ArtifactFolders?

  public init(project: URL) { self.project = project }

  public func scan() -> [LocalArtifact] {
    if let snapshot, snapshot.isCurrent { return readArtifacts(in: snapshot.folders.lazy.map(\.url)) }

    let found = ArtifactFolders(in: project, depth: 3)
    snapshot = found
    return readArtifacts(in: found.folders.lazy.map(\.url))
  }
}

private struct ArtifactFolders {
  struct Folder {
    let url: URL
    let modified: Date?

    init(_ url: URL) {
      self.url = url.standardizedFileURL
      modified = Self.date(of: self.url)
    }

    var isCurrent: Bool { modified != nil && modified == Self.date(of: url) }

    private static func date(of folder: URL) -> Date? {
      (try? FileManager.default.attributesOfItem(atPath: folder.path))?[.modificationDate] as? Date
    }
  }

  let folders: [Folder]
  let complete: Bool

  var isCurrent: Bool { complete && folders.allSatisfy(\.isCurrent) }

  init(in root: URL, depth: Int) {
    var folders = [Folder(root)]
    var complete = true

    let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) { _, _ in
      complete = false
      return true
    }

    if let walk {
      for case let url as URL in walk {
        do {
          guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { continue }
        } catch CocoaError.fileReadNoSuchFile {
          complete = false
          continue
        } catch {
          complete = false
          log.error("Could not read \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
          continue
        }

        let skipped = skippedFolders.contains(url.lastPathComponent)

        if skipped || walk.level >= depth { walk.skipDescendants() }

        if !skipped { folders.append(Folder(url)) }
      }
    }

    self.folders = folders
    self.complete = complete && walk != nil
  }
}

private func readArtifacts(in folders: some Sequence<URL>) -> [LocalArtifact] {
  var seen: Set<String> = []
  let found = folders.compactMap { folder -> LocalArtifact? in
    guard seen.insert(folder.path).inserted, FileManager.default.fileExists(atPath: LocalArtifact.manifestFile(in: folder).path) else { return nil }

    do {
      return try LocalArtifact.read(folder)
    } catch {
      log.error("Unreadable artifact.webmanifest in \(folder.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  return found.sorted { left, right in
    let order = left.manifest.name.localizedStandardCompare(right.manifest.name)
    return order == .orderedSame ? left.folder.path < right.folder.path : order == .orderedAscending
  }
}

/// Yields when a manifest changes or a directory that could contain one moves in or out.
public func artifactChanges(in project: URL, depth: Int = 3) -> AsyncStream<Void> {
  treeChanges(in: project, matching: project) { path, flags in
    affectsArtifactDiscovery(path, flags: flags, depth: depth)
  }
}

func affectsArtifactDiscovery(_ path: Substring, flags: FSEventStreamEventFlags, depth: Int) -> Bool {
  let components = path.split(separator: "/")
  let isManifest = components.last?.caseInsensitiveCompare(LocalArtifact.manifestFilename) == .orderedSame
  let folders = isManifest ? components.dropLast() : components[...]
  guard folders.count <= depth, folders.allSatisfy({ !$0.hasPrefix(".") && !skippedFolders.contains(String($0)) }) else { return false }

  if isManifest { return true }

  let changes = kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed
  return flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir) != 0 && flags & FSEventStreamEventFlags(changes) != 0
}

/// The artifacts whose name or folder contains `query`.
public func artifacts(_ all: [LocalArtifact], matching query: String) -> [LocalArtifact] {
  let query = query.trimmingCharacters(in: .whitespaces)

  guard !query.isEmpty else { return all }

  return all.filter { [$0.manifest.name, $0.folder.path].contains { $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil } }
}

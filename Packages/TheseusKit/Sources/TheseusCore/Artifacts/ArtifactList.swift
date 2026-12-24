import CoreServices
import Foundation

/// Folders no walk of an artifact or project tree enters: dependencies and build output.
let skippedFolders: Set = ["node_modules", "build", "DerivedData", "Pods", "vendor", "dist"]

/// Calls `visit` with each item under `root`, leaving out hidden items, the insides of packages and the folders named in `skipped` with
/// all they hold. Returns false when the walk could not start or could not read part of the tree.
@discardableResult
func walkTree(_ root: URL, skipping skipped: Set<String> = skippedFolders, _ visit: (URL) -> Void) -> Bool {
  var complete = true
  let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) { _, _ in
    complete = false
    return true
  }
  guard let walk else { return false }

  for case let url as URL in walk {
    if skipped.contains(url.lastPathComponent) {
      walk.skipDescendants()
    } else {
      visit(url)
    }
  }

  return complete
}

/// Session activity can prompt a rescan when no window watches the project. Reuse its directory listing until the tree changes.
public actor ArtifactDiscovery {
  private let project: URL
  private var snapshot: ArtifactFolders?

  /// Makes a discovery for the project folder at `project`.
  public init(project: URL) { self.project = project }

  /// The artifacts in the project and in `folders`, the folders added to it.
  public func scan(folders: [URL] = []) -> [LocalArtifact] {
    let roots = [project] + folders

    if let snapshot, snapshot.roots == roots, snapshot.isCurrent { return readArtifacts(in: snapshot.folders.lazy.map(\.url)) }

    let found = ArtifactFolders(in: roots)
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
      do {
        return try FileManager.default.attributesOfItem(atPath: folder.path)[.modificationDate] as? Date
      } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
        return nil
      } catch {
        log.error("Could not read \(folder.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        return nil
      }
    }
  }

  let roots: [URL]
  let folders: [Folder]
  let complete: Bool

  var isCurrent: Bool { complete && folders.allSatisfy(\.isCurrent) }

  init(in roots: [URL]) {
    var folders: [Folder] = []
    var complete = true

    for root in roots {
      folders.append(Folder(root))

      let walked = walkTree(root) { url in
        do {
          guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { return }
        } catch CocoaError.fileReadNoSuchFile {
          complete = false
          return
        } catch {
          complete = false
          log.error("Could not read \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
          return
        }

        folders.append(Folder(url))
      }

      if !walked { complete = false }
    }

    self.roots = roots
    self.folders = folders
    self.complete = complete
  }
}

private func readArtifacts(in folders: some Sequence<URL>) -> [LocalArtifact] {
  var seen: Set<String> = []
  let found = folders.compactMap { folder -> LocalArtifact? in
    guard seen.insert(folder.path).inserted, FileManager.default.fileExists(atPath: LocalArtifact.manifestFile(in: folder).path) else { return nil }

    do {
      return try LocalArtifact.read(folder)
    } catch {
      log.error("Unreadable manifest in \(folder.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  return found.sorted { left, right in
    let order = left.manifest.name.localizedStandardCompare(right.manifest.name)
    return order == .orderedSame ? left.folder.path < right.folder.path : order == .orderedAscending
  }
}

/// Yields when a manifest changes or a directory that could contain one moves in or out.
public func artifactChanges(in project: URL) -> AsyncStream<Void> {
  treeChanges(in: project, matching: project) { path, flags in
    affectsArtifactDiscovery(path, flags: flags)
  }
}

func affectsArtifactDiscovery(_ path: Substring, flags: FSEventStreamEventFlags) -> Bool {
  let components = path.split(separator: "/")
  let isManifest = components.last.map { last in [LocalArtifact.pageManifest, LocalArtifact.appletManifest].contains { last.caseInsensitiveCompare($0) == .orderedSame } } ?? false
  let folders = isManifest ? components.dropLast() : components[...]
  guard folders.allSatisfy({ !$0.hasPrefix(".") && !skippedFolders.contains(String($0)) }) else { return false }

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

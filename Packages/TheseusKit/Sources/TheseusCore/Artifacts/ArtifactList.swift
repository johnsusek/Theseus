import CoreServices
import Foundation

/// Folders the search does not enter: dependencies and build output.
private let skippedFolders: Set = ["node_modules", "build", "DerivedData", "Pods", "vendor", "dist"]

/// The artifacts in `roots` and up to `depth` levels below them, found by their `artifact.webmanifest`, sorted by name. Hidden folders and
/// dependency and build folders are not searched. A manifest that does not decode is logged and left out.
public func findArtifacts(in roots: [URL], depth: Int = 3) -> [LocalArtifact] {
  var found: [String: LocalArtifact] = [:]

  func add(_ folder: URL) {
    let folder = folder.standardizedFileURL

    guard found[folder.path] == nil, FileManager.default.fileExists(atPath: LocalArtifact.manifestFile(in: folder).path) else { return }

    do {
      found[folder.path] = try LocalArtifact.read(folder)
    } catch {
      log.error("Unreadable artifact.webmanifest in \(folder.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
  }

  for root in roots {
    add(root)

    guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }

    for case let url as URL in walk {
      do {
        guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { continue }
      } catch CocoaError.fileReadNoSuchFile {
        continue
      } catch {
        log.error("Could not read \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        continue
      }

      if skippedFolders.contains(url.lastPathComponent) || walk.level >= depth { walk.skipDescendants() }

      if !skippedFolders.contains(url.lastPathComponent) { add(url) }
    }
  }

  return found.values.sorted { left, right in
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

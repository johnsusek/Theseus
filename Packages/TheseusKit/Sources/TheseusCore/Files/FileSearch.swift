import Foundation

public let skippedFileNames: Set<String> = [".git", ".DS_Store"]

func visitParents(of file: URL, below root: String, _ visit: (String) -> Bool) {
  var folder = file.deletingLastPathComponent()

  while folder.path.count > root.count {
    guard visit(folder.path) else { return }

    folder.deleteLastPathComponent()
  }
}

/// The paths under `root` whose name contains `query`, every folder between each and `root`, and everything inside a matching folder.
/// Skipped names and `ignored` paths are left out. The walk stops at `limit` paths and returns no results if cancelled.
@concurrent
public func matchingPaths(_ query: String, root: URL, skipped: Set<String> = skippedFileNames, ignored: Set<String>, limit: Int = 5000) async -> Set<String> {
  let rootPath = root.standardizedFileURL.path
  var found: Set<String> = []
  var matchedFolder: String?

  walkNames(root: root, skipped: skipped, ignored: ignored) { url, path, isFolder in
    if let folder = matchedFolder, !path.hasPrefix(folder + "/") { matchedFolder = nil }

    guard matchedFolder != nil || url.lastPathComponent.localizedStandardContains(query) else { return true }

    if matchedFolder == nil, isFolder { matchedFolder = path }

    found.insert(path)
    visitParents(of: url.standardizedFileURL, below: rootPath) { found.insert($0).inserted }

    return found.count < limit
  }

  return Task.isCancelled ? [] : found
}

/// The files under `root` whose name contains `query`, as one flat list: names starting with it first, then shorter names, then shorter paths. Skipped
/// names and `ignored` paths are left out. The walk stops at `limit` files and returns no results if cancelled.
@concurrent
public func matchingFiles(_ query: String, root: URL, skipped: Set<String> = skippedFileNames, ignored: Set<String>, limit: Int = 500) async -> [URL] {
  var found: [URL] = []

  walkNames(root: root, skipped: skipped, ignored: ignored) { url, _, isFolder in
    guard url.lastPathComponent.localizedStandardContains(query), !isFolder else { return true }

    found.append(url)
    return found.count < limit
  }

  guard !Task.isCancelled else { return [] }

  let rank = { (url: URL) in (url.lastPathComponent.lowercased().hasPrefix(query.lowercased()) ? 0 : 1, url.lastPathComponent.count, url.path.count) }
  return found.sorted { rank($0) < rank($1) }
}

/// Visits every item under `root` with its standardized path and whether it is a folder, depth first, leaving out `skipped` names and excluded items with
/// everything inside them, until `visit` returns false. An item is excluded when it is in `ignored`, unless the last rule of
/// `root`'s `.ignore` file that covers it says otherwise.
private func walkNames(root: URL, skipped: Set<String>, ignored: Set<String>, _ visit: (URL, String, Bool) -> Bool) {
  guard !Task.isCancelled, let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { return }

  let rules = ignoreRules(root: root)
  let base = root.standardizedFileURL.path

  for case let url as URL in walk {
    guard !Task.isCancelled else { return }

    let path = url.standardizedFileURL.path
    let isFolder: Bool

    do {
      isFolder = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
    } catch CocoaError.fileReadNoSuchFile {
      isFolder = false
    } catch {
      log.error("Could not read \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      isFolder = false
    }

    let excluded = isExcluded(path, isFolder: isFolder, ignored: ignored, rules: rules, root: base)

    if skipped.contains(url.lastPathComponent) || excluded {
      // On a file, skipDescendants skips the contents of the next folder instead.
      if isFolder { walk.skipDescendants() }
      continue
    }

    if !visit(url, path, isFolder) { return }
  }
}

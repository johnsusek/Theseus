import Foundation

/// The paths the file tree marks for `changed` absolute file paths: each file under `root`, and every folder between it and `root`,
/// so a collapsed folder shows that something inside it changed.
func markedPaths(_ changed: [String], root: URL) -> Set<String> {
  let rootPath = root.standardizedFileURL.path
  var marked: Set<String> = []

  for path in changed {
    var url = URL(filePath: path).standardizedFileURL
    guard url.path.hasPrefix(rootPath + "/") else { continue }

    while url.path.count > rootPath.count, marked.insert(url.path).inserted {
      url = url.deletingLastPathComponent()
    }
  }

  return marked
}

/// The absolute paths in the NUL-separated output of `git ls-files -z -o -i --exclude-standard --directory` run in `root`. Ignored
/// folders come back whole, so a path counts as ignored when it or a folder above it is in the set.
func ignoredPaths(_ output: String, root: URL) -> Set<String> {
  let base = root.standardizedFileURL
  let paths = output.split(separator: "\0").map { entry in
    base.appending(path: String(entry.hasSuffix("/") ? entry.dropLast() : entry)).standardizedFileURL.path
  }

  return Set(paths)
}

/// Whether `path` or a folder above it, up to `root`, is in `ignored`.
func isIgnored(_ path: String, in ignored: Set<String>, root: String) -> Bool {
  var path = path

  while path.count > root.count {
    if ignored.contains(path) { return true }

    path = (path as NSString).deletingLastPathComponent
  }

  return false
}

/// The paths under `root` whose name contains `query`, every folder between each and `root`, and everything inside a matching folder.
/// Ignored and skipped items are left out, and the walk stops at `limit` paths.
func matchingPaths(_ query: String, root: URL, ignored: Set<String>, skipped: Set<String>, limit: Int = 5000) -> Set<String> {
  let rootPath = root.standardizedFileURL.path
  var found: Set<String> = []
  var matchedFolder: String?
  guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { return found }

  for case let url as URL in walk {
    let path = url.standardizedFileURL.path

    if skipped.contains(url.lastPathComponent) || isIgnored(path, in: ignored, root: rootPath) {
      walk.skipDescendants()
      continue
    }

    if let folder = matchedFolder, !path.hasPrefix(folder + "/") { matchedFolder = nil }

    guard matchedFolder != nil || url.lastPathComponent.localizedStandardContains(query) else { continue }

    if matchedFolder == nil, (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { matchedFolder = path }

    found.formUnion(markedPaths([path], root: root))

    if found.count >= limit { break }
  }

  return found
}

/// The absolute paths under `root` in the output of `git status --porcelain=v1 -z --untracked-files=all -- .` run there: staged,
/// unstaged and untracked. Status paths start at the repository's top, so `prefix` (from `git rev-parse --show-prefix`) is taken off
/// each. A rename or copy names its new path, then its old one, which is skipped.
func uncommittedPaths(_ output: String, prefix: String, root: URL) -> [String] {
  let base = root.standardizedFileURL
  var paths: [String] = []
  var skipsNext = false

  for entry in output.split(separator: "\0") {
    guard !skipsNext else {
      skipsNext = false
      continue
    }

    guard entry.count > 3 else { continue }

    let status = entry.prefix(2)
    skipsNext = status.contains("R") || status.contains("C")
    let path = entry.dropFirst(3)
    guard path.hasPrefix(prefix) else { continue }

    paths.append(base.appending(path: String(path.dropFirst(prefix.count))).standardizedFileURL.path)
  }

  return paths
}

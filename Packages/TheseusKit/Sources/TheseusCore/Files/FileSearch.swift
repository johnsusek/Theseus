import Foundation

/// The file and folder names a file search skips unless told otherwise.
public let skippedFileNames: Set<String> = [".git", ".DS_Store"]

/// The words of a file search: the query split at spaces and the separators file names use, so "code review" finds `code-review.md`.
public func searchWords(_ query: String) -> [String] { query.split { $0.isWhitespace || "-_./".contains($0) }.map(String.init) }

/// Whether `name` contains every one of `words`, in any order, ignoring case and diacritics.
public func nameMatches(_ name: String, words: [String]) -> Bool { !words.isEmpty && words.allSatisfy { name.localizedStandardContains($0) } }

/// Whether each of `words` first shows up in `name` at the start of a word: at the start of the name, after a separator, or at a
/// capital after a lowercase letter, so "search" starts a word of `FileSearch.swift` and "arch" does not.
func startsWords(_ name: String, words: [String]) -> Bool {
  words.allSatisfy { word in
    guard let found = name.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) else { return false }
    guard found.lowerBound > name.startIndex else { return true }

    let before = name[name.index(before: found.lowerBound)]
    return !(before.isLetter || before.isNumber) || (before.isLowercase && name[found.lowerBound].isUppercase)
  }
}

func visitParents(of file: URL, below root: String, _ visit: (String) -> Bool) {
  var folder = file.deletingLastPathComponent()

  while folder.path.count > root.count {
    guard visit(folder.path) else { return }

    folder.deleteLastPathComponent()
  }
}

/// The paths under `root` whose name contains every word of `query`, every folder between each and `root`, and everything inside a
/// matching folder. Skipped names and `ignored` paths are left out. The walk stops at `limit` paths and returns no results if cancelled.
@concurrent
public func matchingPaths(_ query: String, root: URL, skipped: Set<String> = skippedFileNames, ignored: Set<String>, limit: Int = 5000) async -> Set<String> {
  let rootPath = root.standardizedFileURL.path
  let words = searchWords(query)
  var found: Set<String> = []
  var matchedFolder: String?

  walkNames(root: root, skipped: skipped, ignored: ignored) { url, path, isFolder in
    if let folder = matchedFolder, !path.hasPrefix(folder + "/") { matchedFolder = nil }

    guard matchedFolder != nil || nameMatches(url.lastPathComponent, words: words) else { return true }

    if matchedFolder == nil, isFolder { matchedFolder = path }

    found.insert(path)
    visitParents(of: url.standardizedFileURL, below: rootPath) { found.insert($0).inserted }

    return found.count < limit
  }

  return Task.isCancelled ? [] : found
}

/// The files under `roots` whose name contains every word of `query`, as one flat list: names where each word starts a word first, then
/// names starting with the first word, then shorter names, then shorter paths. Skipped names and `ignored` paths are left out. Each
/// root's walk stops at `limit` files, and the search returns no results if cancelled.
@concurrent
public func matchingFiles(_ query: String, in roots: [URL], skipped: Set<String> = skippedFileNames, ignored: Set<String>, limit: Int = 500) async -> [URL] {
  let words = searchWords(query)
  var found: [URL] = []

  for root in roots {
    var count = 0
    walkNames(root: root, skipped: skipped, ignored: ignored) { url, _, isFolder in
      guard nameMatches(url.lastPathComponent, words: words), !isFolder else { return true }

      found.append(url)
      count += 1
      return count < limit
    }
  }

  guard !Task.isCancelled, let first = words.first else { return [] }

  let rank = { (url: URL) in
    let name = url.lastPathComponent
    return (startsWords(name, words: words) ? 0 : 1, name.lowercased().hasPrefix(first.lowercased()) ? 0 : 1, name.count, url.path.count)
  }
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

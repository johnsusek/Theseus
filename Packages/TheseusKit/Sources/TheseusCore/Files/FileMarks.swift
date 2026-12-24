import Foundation

/// How git sees an uncommitted file.
public enum FileChange: Equatable {
  case added, modified, deleted, renamed

  /// The kind for a `git status --porcelain` XY code: untracked counts as added, and a file both renamed and edited as renamed.
  public init(status: Substring) {
    if status == "??" || status.contains("A") {
      self = .added
    } else if status.contains("D") {
      self = .deleted
    } else if status.contains("R") || status.contains("C") {
      self = .renamed
    } else {
      self = .modified
    }
  }

  /// The localized name.
  public var title: String {
    switch self {
      case .added: String(localized: .filesAdded)
      case .modified: String(localized: .filesEdited)
      case .deleted: String(localized: .filesDeleted)
      case .renamed: String(localized: .filesRenamed)
    }
  }
}

/// The marks the file tree shows for `changed` absolute file paths: each file under `root` with its own kind, and every folder between
/// it and `root`, so a collapsed folder shows that something inside it changed. A folder takes its files' kind when they share one,
/// and shows as modified when they differ.
public func markedPaths(_ changed: [String: FileChange], root: URL) -> [String: FileChange] {
  let rootPath = root.standardizedFileURL.path
  var marked: [String: FileChange] = [:]

  for (path, change) in changed {
    let url = URL(filePath: path).standardizedFileURL
    guard url.path.hasPrefix(rootPath + "/") else { continue }

    marked[url.path] = change

    visitParents(of: url, below: rootPath) { parent in
      let folder = marked[parent]
      let merged = folder == nil || folder == change ? change : .modified
      guard folder != merged else { return false }

      marked[parent] = merged
      return true
    }
  }

  return marked
}

/// The absolute paths under `root` in the output of `git status --porcelain=v1 -z --untracked-files=all -- .` run there: staged,
/// unstaged and untracked. Status paths start at the repository's top, so `prefix` (from `git rev-parse --show-prefix`) is taken off
/// each. A rename or copy names its new path, then its old one, which is skipped.
public func uncommittedPaths(_ output: String, prefix: String, root: URL) -> [String: FileChange] {
  let base = root.standardizedFileURL
  var paths: [String: FileChange] = [:]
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

    paths[base.appending(path: String(path.dropFirst(prefix.count))).standardizedFileURL.path] = FileChange(status: status)
  }

  return paths
}

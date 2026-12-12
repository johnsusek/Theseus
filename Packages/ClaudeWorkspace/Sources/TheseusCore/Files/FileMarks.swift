import Foundation
import Subprocess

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
    var url = URL(filePath: path).standardizedFileURL
    guard url.path.hasPrefix(rootPath + "/") else { continue }

    marked[url.path] = change
    url = url.deletingLastPathComponent()

    while url.path.count > rootPath.count {
      let folder = marked[url.path]
      let merged = folder == nil || folder == change ? change : .modified
      guard folder != merged else { break }

      marked[url.path] = merged
      url = url.deletingLastPathComponent()
    }
  }

  return marked
}

/// The absolute paths in the NUL-separated output of `git ls-files -z -o -i --exclude-standard --directory` run in `root`. Ignored
/// folders come back whole, so a path counts as ignored when it or a folder above it is in the set.
public func ignoredPaths(_ output: String, root: URL) -> Set<String> {
  let base = root.standardizedFileURL
  let paths = output.split(separator: "\0").map { entry in
    base.appending(path: String(entry.hasSuffix("/") ? entry.dropLast() : entry)).standardizedFileURL.path
  }

  return Set(paths)
}

/// The git-ignored paths under `root`, empty outside a repository.
public func gitIgnoredPaths(root: URL) async -> Set<String> {
  let result = try? await run(.path("/usr/bin/git"), arguments: ["-C", root.path, "ls-files", "-z", "-o", "-i", "--exclude-standard", "--directory"], output: .string(limit: 1 << 22), error: .discarded)
  guard result?.terminationStatus.isSuccess == true else { return [] }

  return ignoredPaths(result?.standardOutput ?? "", root: root)
}

/// Whether `path` or a folder above it, up to `root`, is in `ignored`.
public func isIgnored(_ path: String, in ignored: Set<String>, root: String) -> Bool {
  var path = path

  while path.count > root.count {
    if ignored.contains(path) { return true }

    path = (path as NSString).deletingLastPathComponent
  }

  return false
}

/// The paths under `root` whose name contains `query`, every folder between each and `root`, and everything inside a matching folder.
/// Skipped names and `ignored` paths are left out, and the walk stops at `limit` paths.
public func matchingPaths(_ query: String, root: URL, skipped: Set<String>, ignored: Set<String>, limit: Int = 5000) -> Set<String> {
  var found: Set<String> = []
  var matchedFolder: String?

  walkNames(root: root, skipped: skipped, ignored: ignored) { url, path in
    if let folder = matchedFolder, !path.hasPrefix(folder + "/") { matchedFolder = nil }

    guard matchedFolder != nil || url.lastPathComponent.localizedStandardContains(query) else { return true }

    if matchedFolder == nil, (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { matchedFolder = path }

    found.formUnion(markedPaths([path: .modified], root: root).keys)
    return found.count < limit
  }

  return found
}

/// The files under `root` whose name contains `query`, as one flat list: names starting with it first, then shorter names, then shorter paths. Skipped
/// names and `ignored` paths are left out, and the walk stops at `limit` files.
public func matchingFiles(_ query: String, root: URL, skipped: Set<String>, ignored: Set<String>, limit: Int = 500) -> [URL] {
  var found: [URL] = []

  walkNames(root: root, skipped: skipped, ignored: ignored) { url, _ in
    guard url.lastPathComponent.localizedStandardContains(query), (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true else { return true }

    found.append(url)
    return found.count < limit
  }

  let rank = { (url: URL) in (url.lastPathComponent.lowercased().hasPrefix(query.lowercased()) ? 0 : 1, url.lastPathComponent.count, url.path.count) }
  return found.sorted { rank($0) < rank($1) }
}

/// A line of a project's `.ignore` file, which search tools such as ripgrep read over `.gitignore` and git leaves alone, so `!notes/`
/// keeps a git-ignored folder searchable.
public struct IgnoreRule {
  public let pattern: NSRegularExpression
  public let negated: Bool
  public let folderOnly: Bool

  /// Whether the rule covers `path`, relative to the project.
  public func matches(_ path: String, isFolder: Bool) -> Bool {
    guard isFolder || !folderOnly else { return false }
    return pattern.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)) != nil
  }
}

/// The rules of the `.ignore` file in `root`, in file order. Patterns follow gitignore: a slash at the start or in the middle anchors
/// one to `root`, `*`, `?` and `[...]` stay within a name, and `**` crosses folders.
public func ignoreRules(root: URL) -> [IgnoreRule] {
  guard let text = try? String(contentsOf: root.appending(path: ".ignore"), encoding: .utf8) else { return [] }

  return text.split(whereSeparator: \.isNewline).compactMap { line -> IgnoreRule? in
    var glob = line.trimmingCharacters(in: .whitespaces)
    guard !glob.isEmpty, !glob.hasPrefix("#") else { return nil }

    let negated = glob.hasPrefix("!")
    if negated { glob.removeFirst() }

    let folderOnly = glob.hasSuffix("/")
    if folderOnly { glob.removeLast() }

    var source = glob.contains("/") ? "^" : "^(?:.*/)?"
    var rest = Substring(glob.hasPrefix("/") ? String(glob.dropFirst()) : glob)

    while let char = rest.first {
      if rest.hasPrefix("**/") {
        source += "(?:.*/)?"
        rest.removeFirst(3)
      } else if rest.hasPrefix("**") {
        source += ".*"
        rest.removeFirst(2)
      } else if char == "[", let close = rest.dropFirst().firstIndex(of: "]") {
        let members = rest[rest.index(after: rest.startIndex)..<close]
        source += members.hasPrefix("!") ? "[^\(members.dropFirst())]" : "[\(members)]"
        rest = rest[rest.index(after: close)...]
      } else {
        switch char {
        case "*": source += "[^/]*"
        case "?": source += "[^/]"
        default: source += NSRegularExpression.escapedPattern(for: String(char))
        }

        rest.removeFirst()
      }
    }

    do {
      return IgnoreRule(pattern: try NSRegularExpression(pattern: source + "$"), negated: negated, folderOnly: folderOnly)
    } catch {
      log.error("Unreadable .ignore pattern \(line, privacy: .public) in \(root.path, privacy: .public)")
      return nil
    }
  }
}

/// Visits every item under `root` with its standardized path, depth first, leaving out `skipped` names and excluded items with
/// everything inside them, until `visit` returns false. An item is excluded when it is in `ignored`, unless the last rule of
/// `root`'s `.ignore` file that covers it says otherwise.
public func walkNames(root: URL, skipped: Set<String>, ignored: Set<String>, _ visit: (URL, String) -> Bool) {
  guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { return }

  let rules = ignoreRules(root: root)
  let base = root.standardizedFileURL.path

  for case let url as URL in walk {
    let path = url.standardizedFileURL.path
    var excluded = ignored.contains(path)

    if !rules.isEmpty {
      let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
      let relative = String(path.dropFirst(base.count + 1))
      if let rule = rules.last(where: { $0.matches(relative, isFolder: isFolder) }) { excluded = !rule.negated }
    }

    if skipped.contains(url.lastPathComponent) || excluded {
      walk.skipDescendants()
      continue
    }

    if !visit(url, path) { return }
  }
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

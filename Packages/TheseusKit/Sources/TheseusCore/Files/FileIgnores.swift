import ClaudeWorkspace
import Foundation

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
  do {
    guard let output = try await git(["ls-files", "-z", "-o", "-i", "--exclude-standard", "--directory"], in: root, limit: 1 << 22) else { return [] }
    return ignoredPaths(output, root: root)
  } catch {
    log.error("git could not list ignored paths in \(root.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    return []
  }
}

/// Whether `path` itself is left out: the last `.ignore` rule that covers it decides, and without one, whether git ignores it.
public func isExcluded(_ path: String, isFolder: Bool, ignored: Set<String>, rules: [IgnoreRule], root: String) -> Bool {
  let relative = String(path.dropFirst(root.count + 1))
  if let rule = rules.last(where: { $0.matches(relative, isFolder: isFolder) }) { return !rule.negated }

  return ignored.contains(path)
}

/// Whether `path` or a folder above it, up to `root`, is left out.
public func isIgnored(_ path: String, isFolder: Bool, in ignored: Set<String>, rules: [IgnoreRule], root: String) -> Bool {
  var path = path
  var isFolder = isFolder

  while path.count > root.count {
    if isExcluded(path, isFolder: isFolder, ignored: ignored, rules: rules, root: root) { return true }

    path = (path as NSString).deletingLastPathComponent
    isFolder = true
  }

  return false
}

/// A line of a project's `.ignore` file, which search tools such as ripgrep read over `.gitignore` and git leaves alone, so `!notes/`
/// keeps a git-ignored folder searchable.
public struct IgnoreRule: Equatable {
  /// The line's glob as a regular expression over a project-relative path.
  public let pattern: NSRegularExpression
  /// Whether the line starts with `!`, which keeps what it covers.
  public let negated: Bool
  /// Whether the line ends with `/`, which covers only folders.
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
  let file = root.appending(path: ".ignore")
  let text: String

  do {
    text = try String(contentsOf: file, encoding: .utf8)
  } catch CocoaError.fileReadNoSuchFile {
    return []
  } catch {
    log.error("Could not read \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    return []
  }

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

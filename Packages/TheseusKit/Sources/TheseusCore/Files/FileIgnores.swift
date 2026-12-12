import Foundation
import Subprocess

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

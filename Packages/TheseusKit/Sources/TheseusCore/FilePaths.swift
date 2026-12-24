import Foundation

/// Turns the paths the model writes, in tool arguments and in markdown links, into file URLs.
public enum FilePaths {
  /// An absolute path, a `~` path, or a path relative to `base`.
  public static func resolve(_ path: String, in base: URL) -> URL {
    URL(filePath: (path as NSString).expandingTildeInPath, relativeTo: base).standardizedFileURL.absoluteURL
  }

  /// The file a transcript link points at, or nil for a web or mail link, which opens as usual.
  /// A `:line` or `:line:column` suffix and a `#L12` fragment are dropped.
  public static func target(ofLink link: Any, in base: URL) -> URL? {
    guard let (path, isAbsolute, _) = parts(ofLink: link) else { return nil }

    let file = withoutLineSuffix(path)

    if file.isEmpty { return nil }

    return isAbsolute ? URL(filePath: file).standardizedFileURL : resolve(file, in: base)
  }

  /// Where in its file a link points: a line from a `:line` or `:line:column` suffix or a `#L12` fragment, a heading anchor from any
  /// other fragment, or nil for none.
  public static func place(ofLink link: Any) -> FilePlace? {
    guard let (path, _, fragment) = parts(ofLink: link) else { return nil }

    if let fragment, let match = fragment.wholeMatch(of: /L(\d+)/) { return Int(match.1).map(FilePlace.line) }

    if let fragment { return fragment.isEmpty ? nil : .anchor(fragment) }

    let numbers = path.split(separator: ":", omittingEmptySubsequences: false).dropFirst().reversed().prefix { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    return numbers.last.flatMap { Int($0) }.flatMap { $0 > 0 ? .line($0) : nil }
  }

  /// A file link's decoded path and its fragment, which is split off before decoding so an escaped `%23` stays in the name. A code
  /// span such as `/Users/me/App/Foo.swift#L12` arrives as a file URL whose path still carries its location, so a trailing `#L` and
  /// digits in a path counts as the fragment too. Nil for a web or mail link.
  private static func parts(ofLink link: Any) -> (path: String, isAbsolute: Bool, fragment: String?)? {
    guard let string = (link as? URL)?.absoluteString ?? (link as? String) else { return nil }

    var path: String
    var fragment: String?
    let isAbsolute: Bool

    if let url = URL(string: string), url.isFileURL {
      path = url.path
      fragment = url.fragment
      isAbsolute = true
    } else {
      // `Package.swift:12` parses as a URL with the scheme `package.swift`, so only `scheme://` and `mailto:` links are web links.
      guard !string.contains("://"), !string.lowercased().hasPrefix("mailto:") else { return nil }

      let pieces = string.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
      path = String(pieces[0]).removingPercentEncoding ?? String(pieces[0])
      fragment = pieces.count > 1 ? String(pieces[1]) : nil
      isAbsolute = false
    }

    if fragment == nil, let match = path.firstMatch(of: /#(L\d+)$/) {
      fragment = String(match.1)
      path = String(path[..<match.range.lowerBound])
    }

    return (path, isAbsolute, fragment)
  }

  /// A missing `url` under `base` found one folder down instead, as when the model writes a path relative to a subproject it changed
  /// into. Nil unless exactly one subfolder has it.
  public static func inSubfolder(_ url: URL, of base: URL) -> URL? {
    let root = base.standardizedFileURL.path + "/"
    guard url.path.hasPrefix(root) else { return nil }

    let relative = String(url.path.dropFirst(root.count))
    let folders: [URL]

    do {
      folders = try FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    } catch {
      log.error("Could not list \(base.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return nil
    }

    let matches = folders.map { $0.appending(path: relative) }.filter { FileManager.default.fileExists(atPath: $0.path) }
    return matches.count == 1 ? matches[0].standardizedFileURL : nil
  }

  /// The path without a `:line` or `:line:column` suffix.
  private static func withoutLineSuffix(_ path: String) -> String {
    var path = path

    while let colon = path.lastIndex(of: ":"), path[path.index(after: colon)...].allSatisfy(\.isNumber) {
      path = String(path[..<colon])
    }

    return path
  }
}

/// A place in a file a link points to.
public enum FilePlace: Equatable, Sendable {
  /// A line number, counted from 1.
  case line(Int)
  /// A Markdown heading's GitHub-style anchor, without `#`.
  case anchor(String)
}

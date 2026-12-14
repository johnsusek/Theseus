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
    guard let string = (link as? URL)?.absoluteString ?? (link as? String) else { return nil }

    // A code span such as `/Users/me/App/Foo.swift:42` arrives as a file URL whose path still carries the suffix.
    if let url = URL(string: string), url.isFileURL {
      let path = withoutLocation(url.path)
      return path.isEmpty ? nil : URL(filePath: path).standardizedFileURL
    }

    // `Package.swift:12` parses as a URL with the scheme `package.swift`, so only `scheme://` and `mailto:` links are web links.
    guard !string.contains("://"), !string.lowercased().hasPrefix("mailto:") else { return nil }

    let path = withoutLocation(string.removingPercentEncoding ?? string)
    return path.isEmpty ? nil : resolve(path, in: base)
  }

  /// The line a transcript link names with a `:line` or `:line:column` suffix or a `#L12` fragment, or nil for none.
  public static func line(ofLink link: Any) -> Int? {
    guard let string = (link as? URL)?.absoluteString ?? (link as? String) else { return nil }

    let path = URL(string: string).flatMap { $0.isFileURL ? $0.path : nil } ?? string.removingPercentEncoding ?? string

    if let hash = path.firstIndex(of: "#") {
      let fragment = path[path.index(after: hash)...]
      return fragment.hasPrefix("L") ? Int(fragment.dropFirst().prefix { $0.isNumber }) : nil
    }

    let numbers = path.split(separator: ":", omittingEmptySubsequences: false).dropFirst().reversed().prefix { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    return numbers.last.flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil }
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

  /// The path without a `#L12` fragment or a `:line` or `:line:column` suffix.
  private static func withoutLocation(_ path: String) -> String {
    var path = path

    if let hash = path.firstIndex(of: "#") { path = String(path[..<hash]) }

    while let colon = path.lastIndex(of: ":"), path[path.index(after: colon)...].allSatisfy(\.isNumber) {
      path = String(path[..<colon])
    }

    return path
  }
}

import ClaudeEngine
import Foundation

/// Which local files a browser tool call would open in a page or upload to one. A page can read what it opens and send on what it is
/// given, so a call that reaches a file outside the project goes to the user first.
public enum BrowserFileAccess {
  /// The browser tools whose calls can reach a local file.
  public static let tools: Set = ["navigate", "tabs_create", "preview_start", "file_upload", "browser_batch"]

  /// The resolved paths outside `project` that a call of `tool` with `input` would open or upload.
  public static func outsideFiles(_ tool: String, _ input: JSONValue, project: URL) -> [String] {
    let root = project.standardizedFileURL.resolvingSymlinksInPath().path

    func outside(_ url: URL?) -> [String] {
      guard let url, url.isFileURL else { return [] }

      let path = url.standardizedFileURL.resolvingSymlinksInPath().path
      return path == root || path.hasPrefix(root + "/") ? [] : [path]
    }

    switch tool {
    case "navigate", "tabs_create", "preview_start":
      guard let address = input["url"]?.string else { return [] }

      return outside(BrowserAddress.url(from: address, in: project))
    case "file_upload":
      return (input["paths"]?.array ?? []).flatMap { path in outside(path.string.map { URL(filePath: $0, relativeTo: project) }) }
    case "browser_batch":
      return (input["actions"]?.array ?? []).flatMap { action in outsideFiles(action["name"]?.string ?? "", action["input"] ?? [:], project: project) }
    default:
      return []
    }
  }
}

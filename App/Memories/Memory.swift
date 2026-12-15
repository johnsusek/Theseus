import ClaudeWorkspace
import Foundation
import TheseusCore

/// One file of a project's Claude memory, with the name, description and type from its frontmatter.
struct Memory: Equatable {
  let url: URL
  let name: String
  let summary: String
  let type: String
  let modified: Date
  /// The conversation that wrote the memory, by session id.
  let origin: String?

  /// The types in the order Group By Type lists them; any other type groups as the last.
  static let types = ["user", "feedback", "project", "reference"]

  var symbol: String {
    switch type {
    case "user": "person"
    case "feedback": "bubble.left"
    case "project": "folder"
    case "reference": "link"
    default: "doc.text"
    }
  }

  var typeTitle: String {
    switch type {
    case "user": String(localized: .memoriesTypeUser)
    case "feedback": String(localized: .memoriesTypeFeedback)
    case "project": String(localized: .memoriesTypeProject)
    case "reference": String(localized: .memoriesTypeReference)
    default: String(localized: .memoriesTypeOther)
    }
  }

  /// The CLI keeps a project's memory beside its transcripts, in a folder named for the project's path with every other character a dash.
  static func folder(of project: URL, in projects: URL) -> URL {
    let slug = String(project.standardizedFileURL.path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
    return projects.appending(path: "\(slug)/memory", directoryHint: .isDirectory)
  }

  /// The memories in `folder` by name, leaving out the MEMORY.md index.
  static func all(in folder: URL) -> [Memory] {
    var files: [URL] = []

    do {
      files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    } catch CocoaError.fileReadNoSuchFile {
    } catch {
      log.error("Could not list the memories in \(folder.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }

    return files.filter { $0.pathExtension == "md" && $0.lastPathComponent != "MEMORY.md" }.map(read).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }

  private static func read(_ url: URL) -> Memory {
    var text = ""

    do {
      text = try String(contentsOf: url, encoding: .utf8)
    } catch CocoaError.fileReadNoSuchFile {
    } catch {
      log.error("Could not read the memory \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }

    let fields = frontmatter(of: text)
    var modified = Date.distantPast

    do {
      modified = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast
    } catch CocoaError.fileReadNoSuchFile {
    } catch {
      log.error("Could not read the memory's date \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }

    return Memory(url: url, name: fields["name"] ?? url.deletingPathExtension().lastPathComponent, summary: fields["description"] ?? "", type: fields["metadata.type"] ?? fields["type"] ?? "", modified: modified, origin: fields["metadata.originSessionId"] ?? fields["originSessionId"])
  }
}

import Foundation

/// Each project's notes folder: a plain folder under `~/.theseus/notes` for the working files that stay out of the project's repository.
/// `index.json` there names each project's folder by the project's path, so two projects with one name get a folder each.
public struct ProjectNotes: Sendable {
  public static let standard = ProjectNotes(root: URL.homeDirectory.appending(path: ".theseus/notes", directoryHint: .isDirectory))

  public let root: URL
  private var indexFile: URL { root.appending(path: "index.json") }

  public init(root: URL) { self.root = root }

  /// The folder of a project that has one.
  public func existingFolder(for project: URL) throws -> URL? {
    try index()[project.standardizedFileURL.path].map { root.appending(path: $0, directoryHint: .isDirectory) }
  }

  /// The project's folder, named after the project and made on first use. A folder already there under the name becomes the project's,
  /// unless another project has it, when the name gains a number.
  public func folder(for project: URL) throws -> URL {
    let key = project.standardizedFileURL.path
    var index = try index()
    var name = index[key] ?? project.lastPathComponent

    if index[key] == nil {
      let taken = Set(index.values.map { $0.lowercased() })
      var number = 2

      while taken.contains(name.lowercased()) {
        name = "\(project.lastPathComponent)-\(number)"
        number += 1
      }
    }

    let folder = root.appending(path: name, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    if index[key] == nil {
      index[key] = name
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
      try encoder.encode(index).write(to: indexFile, options: .atomic)
    }

    return folder
  }

  private func index() throws -> [String: String] {
    do {
      return try JSONDecoder().decode([String: String].self, from: Data(contentsOf: indexFile))
    } catch CocoaError.fileReadNoSuchFile {
      return [:]
    }
  }
}

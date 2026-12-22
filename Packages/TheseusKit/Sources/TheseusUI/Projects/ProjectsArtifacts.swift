import Foundation
import TheseusCore

/// One project's artifacts, as its file discovery found them.
package struct ProjectArtifacts {
  package let path: URL
  package let name: String
  package let artifacts: [LocalArtifact]

  package init(path: URL, name: String, artifacts: [LocalArtifact]) {
    self.path = path
    self.name = name
    self.artifacts = artifacts
  }
}

/// An artifact as the Projects window lists it, with the project whose folder or notes hold it; nil for one in the library.
package struct ListedArtifact: Equatable {
  package let artifact: LocalArtifact
  package let projectPath: URL?
  package let projectName: String?

  package var folder: URL { artifact.folder }
  package var name: String { artifact.manifest.name }
  /// What keeps the row selected across a reload.
  package var key: String { artifact.folder.standardizedFileURL.path }
}

/// The Artifacts table's columns. The raw value is the column identifier and the key of its sort.
package enum ArtifactColumn: String, CaseIterable, Codable {
  case name, project, kind, updated

  /// Names, projects and kinds run A to Z first; dates newest first.
  package var startsAscending: Bool { self != .updated }
}

/// How the Artifacts table orders its rows, from a click on a column's header.
package struct ArtifactOrder: Codable, Equatable {
  package var column = ArtifactColumn.updated
  package var ascending = false

  package init(column: ArtifactColumn = .updated, ascending: Bool = false) {
    self.column = column
    self.ascending = ascending
  }

  /// Every field reads its default here, so an order saved before a field existed keeps the rest.
  package init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init()
    column = try container.decode(.column, else: column)
    ascending = try container.decode(.ascending, else: ascending)
  }
}

/// Every artifact once: the library's, which belong to no project, then each project's. One that a project nested in another also
/// finds belongs to the deeper project.
package func listedArtifacts(_ projects: [ProjectArtifacts], library: [LocalArtifact]) -> [ListedArtifact] {
  var seen: Set<String> = []
  let deepestFirst = projects.sorted { ($0.path.standardizedFileURL.path.count, $0.path.path) > ($1.path.standardizedFileURL.path.count, $1.path.path) }
  let fromLibrary = library.filter { seen.insert($0.folder.standardizedFileURL.path).inserted }.map { ListedArtifact(artifact: $0, projectPath: nil, projectName: nil) }
  let fromProjects = deepestFirst.flatMap { project in
    project.artifacts.filter { seen.insert($0.folder.standardizedFileURL.path).inserted }.map { ListedArtifact(artifact: $0, projectPath: project.path, projectName: project.name) }
  }

  return fromLibrary + fromProjects
}

/// The artifacts whose name or project contains `query`, in `order`; ties go by name, then folder. `updated` holds when each folder
/// last changed, by path; a folder without a date sorts as the oldest. Library artifacts sort before every project, and apps before pages.
package func artifactRows(_ all: [ListedArtifact], matching query: String, order: ArtifactOrder, updated: [String: Date]) -> [ListedArtifact] {
  let query = query.trimmingCharacters(in: .whitespaces)
  let found = query.isEmpty ? all : all.filter { listed in
    [listed.name, listed.projectName ?? ""].contains { $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
  }

  func primary(_ left: ListedArtifact, _ right: ListedArtifact) -> ComparisonResult {
    switch order.column {
    case .name: return left.name.localizedStandardCompare(right.name)
    case .project: return (left.projectName ?? "").localizedStandardCompare(right.projectName ?? "")
    case .kind: return left.artifact.isApplet == right.artifact.isApplet ? .orderedSame : left.artifact.isApplet ? .orderedAscending : .orderedDescending
    case .updated:
      let leftDate = updated[left.key] ?? .distantPast
      let rightDate = updated[right.key] ?? .distantPast
      return leftDate == rightDate ? .orderedSame : leftDate < rightDate ? .orderedAscending : .orderedDescending
    }
  }

  return found.sorted { left, right in
    let first = primary(left, right)

    if first != .orderedSame { return (first == .orderedAscending) == order.ascending }

    let byName = left.name.localizedStandardCompare(right.name)
    return byName == .orderedSame ? left.key < right.key : byName == .orderedAscending
  }
}

/// When the folder or a file directly in it last changed, nil when the folder is gone or can't be read.
package func lastChange(of folder: URL) -> Date? {
  let keys: Set<URLResourceKey> = [.contentModificationDateKey]

  do {
    let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
    return try ([folder] + files).compactMap { try $0.resourceValues(forKeys: keys).contentModificationDate }.max()
  } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
    return nil
  } catch {
    log.error("Could not read when \(folder.path, privacy: .public) changed: \(error.localizedDescription, privacy: .public)")
    return nil
  }
}

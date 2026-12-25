import Foundation
import TheseusCore

/// One project's items, as its file discovery found them.
package struct ProjectLibrary {
  package let path: URL
  package let name: String
  package let items: [Library.Item]

  package init(path: URL, name: String, items: [Library.Item]) {
    self.path = path
    self.name = name
    self.items = items
  }
}

/// An item as the Projects window lists it, with the project whose folder or notes hold it; nil for one in the applet library.
package struct ListedLibraryItem: Equatable {
  package let item: Library.Item
  package let projectPath: URL?
  package let projectName: String?

  package var folder: URL { item.folder }
  package var name: String { item.manifest.name }
  /// What keeps the row selected across a reload.
  package var key: String { item.folder.standardizedFileURL.path }
}

/// The Library table's columns. The raw value is the column identifier and the key of its sort.
package enum LibraryColumn: String, CaseIterable, Codable {
  case name, project, kind, updated

  /// Names, projects and kinds run A to Z first; dates newest first.
  package var startsAscending: Bool { self != .updated }
}

/// How the Library table orders its rows, from a click on a column's header.
package struct LibraryOrder: Codable, Equatable {
  package var column = LibraryColumn.updated
  package var ascending = false

  package init(column: LibraryColumn = .updated, ascending: Bool = false) {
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

/// Every item once: the applet library's, which belong to no project, then each project's. One that a project nested in another also
/// finds belongs to the deeper project.
package func listedLibraryItems(_ projects: [ProjectLibrary], appletLibrary: [Library.Item]) -> [ListedLibraryItem] {
  var seen: Set<String> = []
  let deepestFirst = projects.sorted { ($0.path.standardizedFileURL.path.count, $0.path.path) > ($1.path.standardizedFileURL.path.count, $1.path.path) }
  let fromLibrary = appletLibrary.filter { seen.insert($0.folder.standardizedFileURL.path).inserted }.map { ListedLibraryItem(item: $0, projectPath: nil, projectName: nil) }
  let fromProjects = deepestFirst.flatMap { project in
    project.items.filter { seen.insert($0.folder.standardizedFileURL.path).inserted }.map { ListedLibraryItem(item: $0, projectPath: project.path, projectName: project.name) }
  }

  return fromLibrary + fromProjects
}

/// The items whose name or project contains `query`, in `order`; ties go by name, then folder. `updated` holds when each folder
/// last changed, by path; a folder without a date sorts as the oldest. Applet library items sort before every project, and applets before artifacts.
package func libraryRows(_ all: [ListedLibraryItem], matching query: String, order: LibraryOrder, updated: [String: Date]) -> [ListedLibraryItem] {
  let query = query.trimmingCharacters(in: .whitespaces)
  let found = query.isEmpty ? all : all.filter { listed in
    [listed.name, listed.projectName ?? ""].contains { $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
  }

  func primary(_ left: ListedLibraryItem, _ right: ListedLibraryItem) -> ComparisonResult {
    switch order.column {
    case .name: return left.name.localizedStandardCompare(right.name)
    case .project: return (left.projectName ?? "").localizedStandardCompare(right.projectName ?? "")
    case .kind: return left.item.isApplet == right.item.isApplet ? .orderedSame : left.item.isApplet ? .orderedAscending : .orderedDescending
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

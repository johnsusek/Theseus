import Foundation
import TheseusCore

/// A sidebar row that stands for a thing Add Bookmark acts on.
protocol SidebarRow {
  /// The kind of the row's link, nil for a row without one.
  var linkKind: ItemLink.Kind? { get }
  /// The link's key: a file-backed thing's standardized path, a server's or task's name.
  var linkKey: String { get }
  /// The thing's name, which the link keeps.
  var linkTitle: String { get }
}

extension SidebarRow {
  /// The row's link in `project`, nil for a row without one.
  func link(in project: URL) -> ItemLink? { linkKind.map { ItemLink($0, project: project, key: linkKey, title: linkTitle) } }

  /// What a link to the row's thing reads as, to find the row among a project's bookmarks; nil for a row without a link.
  var rowKey: String? { linkKind.map { ItemLink.rowKey($0, linkKey) } }
}

extension ItemLink {
  /// What a link to a `kind` thing keyed `key` reads as within its project, to find its row.
  static func rowKey(_ kind: Kind, _ key: String) -> String { "\(kind.rawValue)|\(key)" }
}

extension BookmarkStore {
  /// Whether `row`'s thing is bookmarked, without making its link, which reads a file's bookmark data.
  func isBookmarked(_ row: some SidebarRow, in project: URL) -> Bool {
    guard let kind = row.linkKind else { return false }

    return isBookmarked(kind, project: project, key: row.linkKey)
  }
}

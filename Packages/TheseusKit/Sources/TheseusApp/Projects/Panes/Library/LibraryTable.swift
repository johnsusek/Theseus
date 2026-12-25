import AppKit
import TheseusCore
import TheseusUI

extension ListedLibraryItem {
  var kindTitle: String { item.isApplet ? String(localized: .projectsLibraryKindApplet) : String(localized: .projectsLibraryKindArtifact) }

  /// An applet's icon, or a page's symbol.
  @MainActor var mark: Mark {
    guard item.isApplet else { return Mark(symbol: "doc.richtext", label: kindTitle) }

    return Mark(picture: AppletIcon.image(for: item.manifest, points: 16), label: kindTitle)
  }
}

extension PaneTable where Row == ListedLibraryItem {
  /// The Library pane's table: an item per row with its project, kind and when its folder last changed, `updated` says, in
  /// `order` until a header click picks another. An applet the runtime lists, as `applet` gives it, also shows whether it is
  /// on and its state.
  static func library(order: LibraryOrder, updated: @escaping (ListedLibraryItem) -> Date?, applet: @escaping (ListedLibraryItem) -> AppletEntry?) -> PaneTable {
    let on = String(localized: .appletColumnOn)
    let columns: [PaneColumn<ListedLibraryItem>] = [
      .check("on", on, label: on) { applet($0).map { entry in (entry.isOn ? .on : .off, entry.state != .unapproved) } },
      .name(LibraryColumn.name.rawValue, String(localized: .projectsLibraryColumnName), width: 220, minimum: 140, fills: false, sortsAscending: LibraryColumn.name.startsAscending) { listed in
        (listed.name, listed.mark)
      },
      .text(LibraryColumn.project.rawValue, String(localized: .projectsColumnProject), width: 220, minimum: 100, fills: true, sortsAscending: LibraryColumn.project.startsAscending, tip: { (($0.projectPath ?? $0.folder).path as NSString).abbreviatingWithTildeInPath }) { $0.projectName ?? String(localized: .projectsLibraryAllProjects) },
      .text(LibraryColumn.kind.rawValue, String(localized: .projectsLibraryColumnKind), width: 60, sortsAscending: LibraryColumn.kind.startsAscending) { $0.kindTitle },
      .text("state", String(localized: .appletColumnState), width: 90) { applet($0)?.state.title ?? "" },
      .text(LibraryColumn.updated.rawValue, String(localized: .projectsColumnUpdated), width: 100, sortsAscending: LibraryColumn.updated.startsAscending) { updated($0).map { updatedText($0, now: .now) } ?? "" }
    ]

    return PaneTable(columns, autosaveName: "ProjectsLibraryList", label: String(localized: .projectsSectionLibrary), empty: String(localized: .libraryEmpty), order: NSSortDescriptor(key: order.column.rawValue, ascending: order.ascending), id: { $0.key }, typeSelect: \.name)
  }
}

import AppKit
import TheseusCore
import TheseusUI

extension ListedArtifact {
  var kindTitle: String { artifact.isNative ? String(localized: .projectsArtifactsKindApp) : String(localized: .projectsArtifactsKindPage) }
}

extension PaneTable where Row == ListedArtifact {
  /// The Artifacts pane's table: an artifact per row with its project, kind and when its folder last changed, `updated` says, in
  /// `order` until a header click picks another. A native artifact the runtime lists, as `native` gives it, also shows whether it is
  /// on and its state.
  static func artifacts(order: ArtifactOrder, updated: @escaping (ListedArtifact) -> Date?, native: @escaping (ListedArtifact) -> NativeArtifactEntry?) -> PaneTable {
    let on = String(localized: .extensionColumnOn)
    let columns: [PaneColumn<ListedArtifact>] = [
      .check("on", on, label: on) { native($0).map { entry in (entry.isOn ? .on : .off, entry.state != .unapproved) } },
      .name(ArtifactColumn.name.rawValue, String(localized: .projectsArtifactsColumnName), width: 220, minimum: 140, fills: false, sortsAscending: ArtifactColumn.name.startsAscending) { listed in
        (listed.name, Mark(symbol: listed.artifact.isNative ? "app.dashed" : "doc.richtext", label: listed.kindTitle))
      },
      .text(ArtifactColumn.project.rawValue, String(localized: .projectsColumnProject), width: 220, minimum: 100, fills: true, sortsAscending: ArtifactColumn.project.startsAscending, tip: { (($0.projectPath ?? $0.folder).path as NSString).abbreviatingWithTildeInPath }) { $0.projectName ?? String(localized: .projectsArtifactsLibrary) },
      .text(ArtifactColumn.kind.rawValue, String(localized: .projectsArtifactsColumnKind), width: 60, sortsAscending: ArtifactColumn.kind.startsAscending) { $0.kindTitle },
      .text("state", String(localized: .extensionColumnState), width: 90) { native($0)?.state.title ?? "" },
      .text(ArtifactColumn.updated.rawValue, String(localized: .projectsColumnUpdated), width: 100, sortsAscending: ArtifactColumn.updated.startsAscending) { updated($0).map { updatedText($0, now: .now) } ?? "" }
    ]

    return PaneTable(columns, autosaveName: "ProjectsArtifactsList", label: String(localized: .projectsSectionArtifacts), empty: String(localized: .artifactsEmpty), order: NSSortDescriptor(key: order.column.rawValue, ascending: order.ascending), id: { $0.key }, typeSelect: \.name)
  }
}

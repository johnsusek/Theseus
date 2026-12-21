import AppKit
import TheseusCore
import TheseusUI

extension ListedArtifact {
  var kindTitle: String { artifact.isNative ? String(localized: .projectsArtifactsKindApp) : String(localized: .projectsArtifactsKindPage) }
}

extension PaneTable where Row == ListedArtifact {
  /// The Artifacts pane's table: an artifact per row with its project, kind and when its folder last changed, `updated` says, in
  /// `order` until a header click picks another.
  static func artifacts(order: ArtifactOrder, updated: @escaping (ListedArtifact) -> Date?) -> PaneTable {
    let columns: [PaneColumn<ListedArtifact>] = [
      .name(ArtifactColumn.name.rawValue, String(localized: .projectsArtifactsColumnName), width: 220, minimum: 140, fills: false, sortsAscending: ArtifactColumn.name.startsAscending) { listed in
        (listed.name, Mark(symbol: listed.artifact.isNative ? "app.dashed" : "doc.richtext", label: listed.kindTitle))
      },
      .text(ArtifactColumn.project.rawValue, String(localized: .projectsColumnProject), width: 220, minimum: 100, fills: true, sortsAscending: ArtifactColumn.project.startsAscending, tip: { (($0.projectPath ?? $0.folder).path as NSString).abbreviatingWithTildeInPath }) { $0.projectName ?? String(localized: .projectsArtifactsLibrary) },
      .text(ArtifactColumn.kind.rawValue, String(localized: .projectsArtifactsColumnKind), width: 60, sortsAscending: ArtifactColumn.kind.startsAscending) { $0.kindTitle },
      .text(ArtifactColumn.updated.rawValue, String(localized: .projectsColumnUpdated), width: 100, sortsAscending: ArtifactColumn.updated.startsAscending) { updated($0).map { updatedText($0, now: .now) } ?? "" }
    ]

    return PaneTable(columns, autosaveName: "ProjectsArtifacts", label: String(localized: .projectsSectionArtifacts), empty: String(localized: .artifactsEmpty), order: NSSortDescriptor(key: order.column.rawValue, ascending: order.ascending), id: { $0.key }, typeSelect: \.name)
  }
}

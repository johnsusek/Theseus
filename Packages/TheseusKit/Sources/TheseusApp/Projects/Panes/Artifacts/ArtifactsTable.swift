import AppKit
import TheseusCore
import TheseusUI

extension ListedArtifact {
  var kindTitle: String { artifact.isApplet ? String(localized: .projectsArtifactsKindApplet) : String(localized: .projectsArtifactsKindPage) }

  /// An applet's icon, or a page's symbol.
  @MainActor var mark: Mark {
    guard artifact.isApplet else { return Mark(symbol: "doc.richtext", label: kindTitle) }

    return Mark(picture: AppletIcon.image(for: artifact.manifest, points: 16), label: kindTitle)
  }
}

extension PaneTable where Row == ListedArtifact {
  /// The Artifacts pane's table: an artifact per row with its project, kind and when its folder last changed, `updated` says, in
  /// `order` until a header click picks another. An applet the runtime lists, as `applet` gives it, also shows whether it is
  /// on and its state.
  static func artifacts(order: ArtifactOrder, updated: @escaping (ListedArtifact) -> Date?, applet: @escaping (ListedArtifact) -> AppletEntry?) -> PaneTable {
    let on = String(localized: .appletColumnOn)
    let columns: [PaneColumn<ListedArtifact>] = [
      .check("on", on, label: on) { applet($0).map { entry in (entry.isOn ? .on : .off, entry.state != .unapproved) } },
      .name(ArtifactColumn.name.rawValue, String(localized: .projectsArtifactsColumnName), width: 220, minimum: 140, fills: false, sortsAscending: ArtifactColumn.name.startsAscending) { listed in
        (listed.name, listed.mark)
      },
      .text(ArtifactColumn.project.rawValue, String(localized: .projectsColumnProject), width: 220, minimum: 100, fills: true, sortsAscending: ArtifactColumn.project.startsAscending, tip: { (($0.projectPath ?? $0.folder).path as NSString).abbreviatingWithTildeInPath }) { $0.projectName ?? String(localized: .projectsArtifactsLibrary) },
      .text(ArtifactColumn.kind.rawValue, String(localized: .projectsArtifactsColumnKind), width: 60, sortsAscending: ArtifactColumn.kind.startsAscending) { $0.kindTitle },
      .text("state", String(localized: .appletColumnState), width: 90) { applet($0)?.state.title ?? "" },
      .text(ArtifactColumn.updated.rawValue, String(localized: .projectsColumnUpdated), width: 100, sortsAscending: ArtifactColumn.updated.startsAscending) { updated($0).map { updatedText($0, now: .now) } ?? "" }
    ]

    return PaneTable(columns, autosaveName: "ProjectsArtifactsList", label: String(localized: .projectsSectionArtifacts), empty: String(localized: .artifactsEmpty), order: NSSortDescriptor(key: order.column.rawValue, ascending: order.ascending), id: { $0.key }, typeSelect: \.name)
  }
}

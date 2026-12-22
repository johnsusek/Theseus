import AppKit
import TheseusCore

extension PaneTable where Row == DoctorProblem {
  /// The Doctor pane's list of problems: each one's mark and title, what it is about, its area and its project.
  static func problems() -> PaneTable {
    let columns: [PaneColumn<DoctorProblem>] = [
      .name("problem", String(localized: .projectsDoctorColumnProblem), width: 260, minimum: 60) { ($0.title, $0.mark) },
      .text("item", String(localized: .projectsDoctorColumnItem), width: 180, minimum: 60, fills: true, style: { label in
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingMiddle
      }, tip: { $0.item }) { $0.item },
      .text("area", String(localized: .projectsDoctorColumnArea), width: 100, minimum: 60) { $0.areaTitle },
      .text("project", String(localized: .projectsColumnProject), width: 160, minimum: 60, tip: { $0.project.map { ($0.path as NSString).abbreviatingWithTildeInPath } }) { $0.projectTitle }
    ]

    return PaneTable(columns, autosaveName: "SettingsDoctor", label: String(localized: .projectsDoctorProblems), empty: String(localized: .projectsDoctorNone), id: { $0.id }, typeSelect: \.title)
  }
}

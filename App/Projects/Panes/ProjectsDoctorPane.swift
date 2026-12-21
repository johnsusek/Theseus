import AppKit
import TheseusCore

/// The Doctor row's pane: the problems in Claude's setup for the user and every project, errors first, over the selected one's
/// explanation, actions and the file behind it. The checks run again when the window comes forward and when the row is picked.
final class ProjectsDoctorPane: NSSplitViewController, ProjectsPane {
  private let services: AppServices
  /// Show in <List>: picks the section that holds what a problem is about.
  var onShow: (ProjectsSection) -> Void = { _ in }
  private let findings = DoctorFindings()
  private let table = PaneTable.problems()
  private let detail = DoctorDetail()
  private var term = ""
  /// All, Errors or Warnings.
  let filterBar: PaneFilterBar? = PaneFilterBar([
    PaneFilter(id: "severity", label: String(localized: .projectsDoctorProblems), options: [
      PaneFilter.Option(value: "", title: String(localized: .projectsFilterAll)),
      PaneFilter.Option(value: "errors", title: String(localized: .projectsFilterErrors)),
      PaneFilter.Option(value: "warnings", title: String(localized: .projectsFilterWarnings))
    ])
  ])

  init(services: AppServices) {
    self.services = services
    super.init(nibName: nil, bundle: nil)
    table.bar = filterBar
    filterBar?.onChange = { [unowned self] in showRows() }
    stack(table, over: detail, autosaveName: "ProjectsDoctor")
    table.onSelect = { [unowned self] in detail.show(table.selected) }
    table.menuItems = { [unowned self] in menuItems($0) }
    detail.onShow = { [unowned self] in showList($0) }
    detail.onFix = { [unowned self] in fix($0) }
    keepCurrent(self) { pane in pane.showRows() }
    NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey(_:)), name: NSWindow.didBecomeKeyNotification, object: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectsDoctorPane is built in code") }

  func didShow() { refresh() }

  var badge: Int? { findings.problems.isEmpty ? nil : findings.problems.count }

  var rowTable: RowSelecting { table }

  var subtitle: String { doctorLine(findings.problems) }

  func find(_ text: String) {
    term = text
    showRows()
  }

  /// The problems the filter bar and the search field leave, the field matching what each column shows.
  private func showRows() {
    let severity = filterBar?.value("severity") ?? ""
    let problems = severity.isEmpty ? findings.problems : findings.problems.filter { $0.kind.isError == (severity == "errors") }
    guard !term.isEmpty else { return table.show(problems) }

    table.show(problems.filter { problem in [problem.title, problem.item, problem.areaTitle, problem.projectTitle].contains { $0.localizedCaseInsensitiveContains(term) } })
  }

  @objc private func windowBecameKey(_ notification: Notification) {
    guard (notification.object as? NSWindow)?.windowController is ProjectsWindowController else { return }

    refresh()
  }

  private func refresh() {
    findings.refresh(projects: services.workspace.projects.map(\.path))
  }

  // MARK: Actions

  private func menuItems(_ problem: DoctorProblem) -> [NSMenuItem] {
    let item = { (title: String, action: Selector) in
      let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
      item.target = self
      item.representedObject = problem
      return item
    }

    var items = [item(String(localized: .projectsDoctorFix), #selector(fixProblem(_:)))]

    if let section = problem.section { items.append(item(String(localized: .projectsDoctorShowIn(list: section.title)), #selector(showProblemList(_:)))) }

    if problem.file != nil { items += [.separator(), item(String(localized: .changesReveal), #selector(revealProblem(_:)))] }

    return items
  }

  @objc private func fixProblem(_ sender: NSMenuItem) {
    guard let problem = sender.representedObject as? DoctorProblem else { return }

    fix(problem)
  }

  @objc private func showProblemList(_ sender: NSMenuItem) {
    guard let problem = sender.representedObject as? DoctorProblem else { return }

    showList(problem)
  }

  @objc private func revealProblem(_ sender: NSMenuItem) {
    guard let file = (sender.representedObject as? DoctorProblem)?.file else { return }

    NSWorkspace.shared.activateFileViewerSelecting([file])
  }

  private func showList(_ problem: DoctorProblem) {
    guard let section = problem.section else { return }

    onShow(section)
  }

  /// Opens a new conversation with the problem as its draft, in the project's window, or in Scratch for the user's own setup. Anything
  /// already typed in the blank conversation stays, above the problem.
  private func fix(_ problem: DoctorProblem) {
    let folder = problem.project ?? services.workspace.scratchDirectory
    services.windows.openConversation(in: folder)
    guard let conversation = services.windows.window(for: folder)?.current, conversation.isBlank else { return }

    let draft = conversation.content.prompt.draft
    conversation.content.prompt.draft = draft.isEmpty ? problem.prompt : draft + "\n\n" + problem.prompt
  }
}

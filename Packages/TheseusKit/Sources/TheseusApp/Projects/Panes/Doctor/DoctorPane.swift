import AppKit
import ClaudeWorkspace
import TheseusCore

/// The Doctor row's pane: the problems in Claude's setup for the user and every project, or for the user and the picked project,
/// errors first, over the selected one's explanation, actions and the file behind it. The checks run again when the window comes
/// forward and when the row is picked.
final class DoctorPane: NSSplitViewController, SectionPane {
  private let services: AppServices
  /// Show in <Section>: picks the section that holds what a problem is about.
  var onShow: (ProjectsSection) -> Void = { _ in }
  private let findings = DoctorFindings()
  private let table = PaneTable.problems()
  private let detail = DoctorDetail()
  private let checkupButton = NSButton(title: String(localized: .projectsDoctorCheckup), target: nil, action: nil)
  private let memoriesButton = NSButton(title: String(localized: .projectsDoctorReviewMemories), target: nil, action: nil)
  /// All, Errors or Warnings.
  let filterBar: PaneFilterBar? = PaneFilterBar([
    PaneFilter(id: "severity", label: String(localized: .projectsDoctorProblems), options: [
      PaneFilter.Option(value: "", title: String(localized: .projectsFilterAll)),
      PaneFilter.Option(value: "errors", title: String(localized: .projectsFilterErrors), symbol: "xmark.octagon"),
      PaneFilter.Option(value: "warnings", title: String(localized: .projectsFilterWarnings), symbol: "exclamationmark.triangle")
    ])
  ])

  init(services: AppServices) {
    self.services = services
    super.init(nibName: nil, bundle: nil)

    for (button, action) in [(memoriesButton, #selector(reviewMemories(_:))), (checkupButton, #selector(runCheckup(_:)))] {
      button.controlSize = .small
      button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
      button.target = self
      button.action = action
    }

    // Memories belong to one project, so the review waits for one to be picked.
    memoriesButton.isEnabled = false
    filterBar?.trailingViews = [memoriesButton, checkupButton]
    table.bar = filterBar
    filterBar?.onChange = { [unowned self] in showRows() }
    stack(table, over: detail, autosaveName: "ProjectsDoctor")
    table.onSelect = { [unowned self] in detail.show(table.selected) }
    table.menuItems = { [unowned self] in menuItems($0) }
    table.symbol = ProjectsSection.doctor.symbol
    detail.onShow = { [unowned self] in showSection($0) }
    detail.onFix = { [unowned self] in fix($0) }
    keepCurrent(self) { pane in pane.showRows() }
    NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey(_:)), name: NSWindow.didBecomeKeyNotification, object: nil)
    // The sidebar's count reads the problems before the pane first shows.
    refresh()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("DoctorPane is built in code") }

  func didShow() { refresh() }

  var scope: String? {
    didSet {
      memoriesButton.isEnabled = scope != nil

      if scope != oldValue { showRows() }
    }
  }

  func count(in path: String?) -> Int? { problems(in: path).count }

  var rowTable: RowSelecting { table }

  var subtitle: String { doctorLine(problems(in: scope)) }

  /// The problems of the user's setup and of the project at `path`, or every problem when nil.
  private func problems(in path: String?) -> [DoctorProblem] {
    findings.problems.filter { path == nil || $0.project == nil || $0.project?.path == path }
  }

  /// The picked project's problems the filter bar leaves.
  private func showRows() {
    let severity = filterBar?.value("severity") ?? ""
    table.show(problems(in: scope).filter { severity.isEmpty || $0.kind.isError == (severity == "errors") })
  }

  @objc private func windowBecameKey(_ notification: Notification) {
    guard let window = viewIfLoaded?.window, notification.object as? NSWindow === window else { return }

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

    if let section = problem.section { items.append(item(String(localized: .projectsDoctorShowIn(list: section.title)), #selector(showProblemSection(_:)))) }

    if let file = problem.file, canReveal(file) { items += [.separator(), item(String(localized: .changesReveal), #selector(revealProblem(_:)))] }

    return items
  }

  @objc private func fixProblem(_ sender: NSMenuItem) {
    guard let problem = sender.representedObject as? DoctorProblem else { return }

    fix(problem)
  }

  @objc private func showProblemSection(_ sender: NSMenuItem) {
    guard let problem = sender.representedObject as? DoctorProblem else { return }

    showSection(problem)
  }

  @objc private func revealProblem(_ sender: NSMenuItem) {
    guard let file = (sender.representedObject as? DoctorProblem)?.file else { return }

    NSWorkspace.shared.activateFileViewerSelecting([file])
  }

  private func showSection(_ problem: DoctorProblem) {
    guard let section = problem.section else { return }

    onShow(section)
  }

  /// Opens a new conversation with the problem as its draft, in the project's window, or in Scratch for the user's own setup.
  private func fix(_ problem: DoctorProblem) {
    services.windows.draftConversation(in: problem.project ?? services.workspace.scratchDirectory, problem.prompt)
  }

  /// Sends /doctor, the CLI's own checkup, in a new conversation in the picked project's window, or in Scratch with every project
  /// listed. Claude looks at what these checks can't (usage, instructions, hooks, permissions) and asks before changing anything.
  @objc private func runCheckup(_ sender: Any?) {
    send("/doctor", in: scope.map { URL(filePath: $0, directoryHint: .isDirectory) } ?? services.workspace.scratchDirectory)
  }

  /// Asks Claude, in a new conversation in the picked project's window, which of the project's memories are out of date.
  @objc private func reviewMemories(_ sender: Any?) {
    guard let scope else { return NSSound.beep() }

    let project = URL(filePath: scope, directoryHint: .isDirectory)
    let folder = ClaudeConfig.memoryFolder(of: project, in: ClaudePaths.configDirectory.appending(path: "projects"))
    send(String(localized: .projectsDoctorReviewMemoriesPrompt(folder: (folder.path as NSString).abbreviatingWithTildeInPath)), in: project)
  }

  private func send(_ text: String, in folder: URL) {
    services.windows.openConversation(in: folder)
    guard let conversation = services.windows.window(for: folder)?.current, conversation.isBlank else { return NSSound.beep() }

    conversation.send(text)
  }
}

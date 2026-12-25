import AppKit
import TheseusCore

/// The Coach row's pane: what Claude Code's /insights command last made of the user's conversations. One table lists the report's
/// advice and another the conversations the report counted for the picked project, one showing at a time over the selected row's
/// text and actions. Run Insights sends the command in a new conversation, and the report is read again when the window comes
/// forward and when the row is picked. The Skills view shows what /skill-doctor prints for the picked project in place of both.
final class CoachPane: NSSplitViewController, SectionPane {
  private let services: AppServices
  private let findings = CoachFindings()
  private let advice = PaneTable.advice()
  private let conversations = PaneTable.conversations()
  private let detail = CoachDetail()
  private let usage = SkillUsage()
  private let skills = CoachSkills()
  private let runButton = NSButton(title: String(localized: .projectsCoachRun), target: nil, action: nil)
  /// Advice, Conversations or Skills.
  private let bar = PaneFilterBar([
    PaneFilter(id: "view", label: String(localized: .projectsCoachView), options: [
      PaneFilter.Option(value: "", title: String(localized: .projectsCoachViewAdvice)),
      PaneFilter.Option(value: "conversations", title: String(localized: .projectsCoachViewConversations)),
      PaneFilter.Option(value: "skills", title: String(localized: .projectsCoachViewSkills))
    ])
  ])
  /// The table the filter bar picks, or Advice under Skills, which has no table.
  private var table: PaneTable<CoachRow> { bar.value("view") == "conversations" ? conversations : advice }
  private var showsSkills: Bool { bar.value("view") == "skills" }

  init(services: AppServices) {
    self.services = services
    super.init(nibName: nil, bundle: nil)
    runButton.controlSize = .small
    runButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    runButton.target = self
    runButton.action = #selector(runInsights(_:))
    bar.trailingViews = [runButton]
    bar.onChange = { [unowned self] in showPick() }
    stack(CoachLists(bar: bar, tables: [advice, conversations, skills]), over: detail, autosaveName: "ProjectsCoach")

    for list in [advice, conversations] {
      // The table out of sight selects nothing the detail should follow.
      list.onSelect = { [unowned self, unowned list] in
        if list === table, !showsSkills { detail.show(list.selected) }
      }
      list.menuItems = { [unowned self] in menuItems($0) }
      list.symbol = ProjectsSection.coach.symbol
    }

    conversations.onOpen = { [unowned self] in open($0) }
    conversations.onSort = { [unowned self] in showRows() }
    detail.canOpen = { [unowned self] in self.services.workspace.session($0.id) != nil }
    detail.onAct = { [unowned self] in act(on: $0) }
    detail.onCopy = { [unowned self] in copy($0) }
    keepCurrent(self) { pane in pane.showRows() }
    showPick()
    NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey(_:)), name: NSWindow.didBecomeKeyNotification, object: nil)
    // The sidebar's count reads the report before the pane first shows.
    findings.refresh()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("CoachPane is built in code") }

  func didShow() {
    findings.refresh()

    if showsSkills { usage.refresh(in: folder) }
  }

  var scope: String? {
    didSet {
      guard scope != oldValue else { return }

      showRows()

      if showsSkills { usage.refresh(in: folder) }
    }
  }

  /// The report's pieces of advice, which are about every project, and under a project the conversations of its that the report
  /// counted, so the row lists only under the projects the report covers.
  func count(in path: String?) -> Int? {
    guard let path else { return findings.report.advice.count }

    return findings.report.sessions.count { $0.project == path }
  }

  var filterBar: PaneFilterBar? { bar }

  var rowTable: RowSelecting { table }

  var subtitle: String {
    findings.report.date.map { String(localized: .projectsCoachSubtitle(date: $0.formatted(date: .abbreviated, time: .omitted))) } ?? ""
  }

  /// Shows the table the filter bar picks in place of the other, as icons where the other showed so, over its selected row. It
  /// takes the keyboard when the other had it. Skills shows the /skill-doctor report in place of both, run again each time it is
  /// picked on screen; the window restores the pick before the pane shows, and didShow runs it then.
  private func showPick() {
    let shown = table
    let other = shown === advice ? conversations : advice
    let hadFocus = (viewIfLoaded?.window?.firstResponder as? NSView)?.isDescendant(of: other.view) == true
    shown.showsIcons = other.showsIcons
    other.view.isHidden = true
    shown.view.isHidden = showsSkills
    skills.view.isHidden = !showsSkills
    runButton.isHidden = showsSkills
    detail.show(showsSkills ? nil : shown.selected)

    if showsSkills {
      if viewIfLoaded?.window != nil { usage.refresh(in: folder) }

      return
    }

    if hadFocus { shown.takeFocus() }
  }

  /// Lists the report's advice and the picked project's conversations. A part of the report that is there and does not read says
  /// so, in place of the line for one /insights has not written.
  private func showRows() {
    let report = findings.report
    advice.emptyText = String(localized: report.adviceReading == .unreadable ? .projectsCoachUnreadable : .projectsCoachNone)
    advice.show(report.advice.map(CoachRow.advice))
    conversations.emptyText = String(localized: report.sessionsReading == .unreadable ? .projectsCoachConversationsUnreadable : .projectsCoachConversationsNone)
    conversations.show(sessionRows(report.sessions))
    skills.show(usage.state)

    // A table reports only a change of selection, and a row that stays selected can read differently in a newer report.
    if !showsSkills, table.selected != detail.row { detail.show(table.selected) }
  }

  /// The picked project's conversations in the header's order, which starts newest first as the report lists them.
  private func sessionRows(_ sessions: [CoachSession]) -> [CoachRow] {
    let rows = sessions.filter { scope == nil || $0.project == scope }.map { CoachRow.session($0, title: title($0)) }
    guard let order = conversations.order, let key = order.key else { return rows }

    return rows.sorted { order.ascending ? $0.precedes($1, by: key) : $1.precedes($0, by: key) }
  }

  /// The conversation's title where the workspace still lists it, else the first line of its first prompt.
  private func title(_ session: CoachSession) -> String {
    let own = services.workspace.session(session.id)?.title ?? session.firstPrompt
    return own.split(whereSeparator: \.isNewline).first.map(String.init) ?? session.id
  }

  @objc private func windowBecameKey(_ notification: Notification) {
    guard let window = viewIfLoaded?.window, notification.object as? NSWindow === window else { return }

    findings.refresh()
  }

  // MARK: Actions

  private func menuItems(_ row: CoachRow) -> [NSMenuItem] {
    let item = { (title: LocalizedStringResource, action: Selector) in
      let item = NSMenuItem(title: String(localized: title), action: action, keyEquivalent: "")
      item.target = self
      item.representedObject = row
      return item
    }

    switch row {
    case .advice(let advice):
      let acts = advice.prompt == nil ? [] : [item(.projectsCoachTry, #selector(actOnRow(_:)))]
      return advice.snippet == nil ? acts : acts + [item(.projectsCoachCopy, #selector(copyRow(_:)))]
    case .session(let session, _):
      return services.workspace.session(session.id) == nil ? [] : [item(.projectsCoachOpenConversation, #selector(actOnRow(_:)))]
    }
  }

  @objc private func actOnRow(_ sender: NSMenuItem) {
    if let row = sender.representedObject as? CoachRow { act(on: row) }
  }

  @objc private func copyRow(_ sender: NSMenuItem) {
    if let advice = (sender.representedObject as? CoachRow)?.advice { copy(advice) }
  }

  /// Advice starts a conversation with its prompt as the draft; a conversation opens.
  private func act(on row: CoachRow) {
    switch row {
    case .advice(let advice):
      if let prompt = advice.prompt { services.windows.draftConversation(in: folder, prompt) }
    case .session:
      open(row)
    }
  }

  /// Return or a double-click opens a conversation in its project's window; advice has nothing to open.
  private func open(_ row: CoachRow) {
    guard let counted = row.session else { return }
    guard let session = services.workspace.session(counted.id) else { return NSSound.beep() }

    services.windows.showConversation(session)
  }

  private func copy(_ advice: CoachAdvice) {
    guard let snippet = advice.snippet else { return }

    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(snippet, forType: .string)
  }

  /// Where a conversation the pane starts opens: the picked project's window, or Scratch with every project listed.
  private var folder: URL { scope.map { URL(filePath: $0, directoryHint: .isDirectory) } ?? services.workspace.scratchDirectory }

  /// Sends /insights in a new conversation. The command is sent, not drafted, since it only runs as the whole prompt and the blank
  /// conversation may hold a draft. It reads every project's conversations wherever it runs.
  @objc private func runInsights(_ sender: Any?) {
    services.windows.openConversation(in: folder)
    guard let conversation = services.windows.window(for: folder)?.current, conversation.isBlank else { return NSSound.beep() }

    conversation.send("/insights")
  }
}

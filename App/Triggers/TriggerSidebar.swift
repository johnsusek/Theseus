import AppKit
import TheseusCore
import TheseusUI
import Triggers

/// A project window's triggers list: each trigger file with its state and its latest runs under it, or a line saying there are none.
/// Pinned triggers list first under Pinned, with the rest under the list's name. A click on a trigger shows its file; a click on a run opens the run's session.
final class TriggerSidebar: SidebarListController<TriggerListRow>, SidebarList, LinkSource {
  private static let triggerCell = NSUserInterfaceItemIdentifier("TriggerCell")
  private static let runCell = NSUserInterfaceItemIdentifier("TriggerRunCell")
  private let files: ProjectFiles
  private let triggers: Triggers
  var onTrigger: (TriggerItem) -> Void = { _ in }
  var onRun: (TriggerRun) -> Void = { _ in }
  weak var commandTarget: AnyObject?
  /// The window's session commands, which carry out a row's Pin and Add Bookmark.
  weak var linkTarget: AnyObject?
  private var all: [TriggerItem] = []
  private var agentOn = true

  init(files: ProjectFiles, triggers: Triggers, pins: LinkStore) {
    self.files = files
    self.triggers = triggers
    super.init(label: String(localized: .sidebarTriggers), empty: String(localized: .triggersEmpty), headers: .flat, opensOn: .click, links: pins, id: \.id)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("TriggerSidebar is built in code") }

  override var linkProject: URL? { files.project }

  var barContent: FilterBarContent? { FilterBarContent(new: (String(localized: .triggerNew), #selector(ProjectWindowController.newTrigger(_:)), nil)) }

  /// Yellow while the project has triggers.
  var tint: NSColor? { triggers.items(in: files).isEmpty ? nil : .systemYellow }

  func activate(_ activation: SidebarActivation) {
    keepCurrent(activation) { [weak self] _ in self?.refresh() }
    followLinks(activation, animated: true)
  }

  /// Lists the project's triggers. The rows are rebuilt only when a trigger or the agent changes; otherwise the visible triggers
  /// refresh in place, so their next run times follow the clock.
  private func refresh() {
    let items = triggers.items(in: files)
    let agentOn = triggers.agentStatus == .enabled
    showsEmpty = items.isEmpty

    guard items != all || agentOn != self.agentOn else { return refreshCells() }

    // A trigger added, removed or run animates; the agent turning on or off rebuilds the rows at once.
    let animates = agentOn == self.agentOn
    all = items
    self.agentOn = agentOn
    relist(animated: animates)
  }

  /// Selects the trigger at `path` when it lists.
  func select(_ path: String) { select(TriggerListRow.ID.trigger(path), waits: false) }

  /// The triggers the filter text matches.
  override func sections() -> [Section] {
    let listed = query.isEmpty ? all : all.filter { $0.name.localizedStandardContains(query) }
    return [Section(rows: listed.map(TriggerListRow.trigger))]
  }

  /// A trigger's latest runs, newest first.
  override func children(of row: TriggerListRow) -> [TriggerListRow] {
    guard case .trigger(let item) = row else { return [] }

    return item.runs.prefix(20).map(TriggerListRow.run)
  }

  override func lines(of row: TriggerListRow) -> Int {
    guard case .trigger = row else { return 1 }

    return 2
  }

  override func open(_ row: TriggerListRow) {
    switch row {
    case .trigger(let item): onTrigger(item)
    case .run(let run): onRun(run)
    }
  }

  /// A trigger: a symbol for its event, its name and its state. A run: its outcome and when it started, with the model's last reply as
  /// the tooltip.
  override func cell(for row: TriggerListRow, shown: NSView?) -> NSView? {
    switch row {
    case .trigger(let item):
      let cell = shown as? SidebarRowCell ?? outline.rowCell(Self.triggerCell, showsBookmark: true)
      cell.show(mark: item.mark(agentOn: agentOn))
      cell.show(title: item.name, subtitle: triggerStateText(item, agentOn: agentOn))
      cell.toolTip = item.registryError ?? item.path
      return cell
    case .run(let run):
      let cell = shown as? SidebarRowCell ?? outline.rowCell(Self.runCell, followsRowSize: true)
      cell.show(title: runTitle(run))
      cell.toolTip = run.summary

      if run.outcome == .failed || run.outcome == .blocked {
        cell.title.textColor = .systemRed
      } else if run.session == nil {
        cell.title.textColor = .secondaryLabelColor
      } else {
        cell.title.textColor = .labelColor
      }

      return cell
    }
  }

  override func typeSelectTitle(of row: TriggerListRow) -> String? {
    guard case .run(let run) = row else { return nil }

    return runTitle(run)
  }

  private func runTitle(_ run: TriggerRun) -> String { String(localized: .triggerRunRow(outcome: run.outcome.title, time: run.started.formatted(date: .abbreviated, time: .shortened))) }

  /// Approve or Revoke, Pause, Run Now and Show File for a trigger, and the switch that pauses every trigger.
  override func menuItems(for row: TriggerListRow) -> [NSMenuItem] {
    guard case .trigger(let item) = row else { return [] }

    let isApproved = item.state.canRun
    var entries: [(LocalizedStringResource, Selector)] = [(isApproved ? .triggerMenuRevoke : .triggerMenuApprove, isApproved ? #selector(ProjectWindowController.revokeTrigger(_:)) : #selector(ProjectWindowController.approveTrigger(_:)))]

    if item.state.canRun {
      entries.append((item.state == .paused ? .triggerMenuResume : .triggerMenuPause, #selector(ProjectWindowController.toggleTriggerPaused(_:))))
      entries.append((.triggerMenuRunNow, #selector(ProjectWindowController.runTriggerNow(_:))))
    }

    entries.append((.triggerMenuShowFile, #selector(ProjectWindowController.showTriggerFile(_:))))

    let items = entries.map { title, action in
      let menuItem = NSMenuItem(title: String(localized: title), action: action, keyEquivalent: "")
      menuItem.target = commandTarget
      menuItem.representedObject = item.path
      return menuItem
    }
    let pauseAll = NSMenuItem(title: String(localized: .menuProjectPauseAllTriggers), action: #selector(AppDelegate.togglePauseAllTriggers(_:)), keyEquivalent: "")
    return items + linkItems(for: row, target: linkTarget) + [.separator(), pauseAll]
  }
}

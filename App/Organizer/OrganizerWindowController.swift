import AppKit
import ClaudeEngine
import ClaudeWorkspace
import SwiftUI
import TheseusCore
import TheseusUI

/// One window listing what Claude loads in every folder: Overview, Doctor and a section per kind, each with its table and the selected
/// row's detail. Disk is read each time the window becomes key; the probe runs when the window opens and for the Viewer menu's Reload,
/// because each run launches the user's stdio servers.
final class OrganizerWindowController: NSWindowController, NSWindowDelegate {
  static let shared = OrganizerWindowController()
  private let sources = OrganizerSourceList()
  private let content = OrganizerContent()
  private let probe = OrganizerProbe()
  private let folder: URL
  private let installation: ClaudeInstallation?
  private var reading: Task<Void, Never>?
  private var checking: Task<Void, Never>?
  private var fetching: Task<Void, Never>?
  /// Nil until disk is first read, so no kind shows as empty before then.
  private var disk: UserScope?
  private var installed = UpstreamCheck.Installed()
  private var replies = UserScope.Probe()
  private var installationCheck = UserScope.Check(.installationCheck, status: .running)
  private var published: UpstreamCheck.Published?

  private init() {
    guard let app = NSApp.delegate as? AppDelegate else { fatalError("The Organizer needs the app delegate") }

    folder = app.workspace.recordsURL.deletingLastPathComponent().appending(path: "Organizer")
    installation = app.workspace.installation

    let split = NSSplitViewController()
    let sidebar = NSSplitViewItem(sidebarWithViewController: sources)

    sidebar.minimumThickness = 170
    sidebar.maximumThickness = 280
    split.splitViewItems = [sidebar, NSSplitViewItem(viewController: content)]
    split.splitView.autosaveName = "Organizer"

    let window = NSWindow(contentViewController: split)

    window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
    window.title = String(localized: .organizerTitle)
    window.setContentSize(NSSize(width: 1100, height: 640))
    window.contentMinSize = NSSize(width: 760, height: 360)
    window.isReleasedWhenClosed = false
    window.setFrameAutosaveName("Organizer")
    super.init(window: window)
    window.delegate = self
    sources.onSelect = { [unowned self] in show($0) }
    content.onOpen = { [unowned self] section, row in
      // Selecting the section shows it, through the source list's own selection change.
      sources.select(section)
      if let row { content.select(row) }
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  override func showWindow(_ sender: Any?) {
    let opening = window?.isVisible != true

    super.showWindow(sender)
    if opening { measure() }
  }

  func windowDidBecomeKey(_ notification: Notification) { read() }

  func windowWillClose(_ notification: Notification) {
    probe.stop()
    checking?.cancel()
    fetching?.cancel()
    fetching = nil
  }

  @objc func reloadViewerPage(_ sender: Any?) {
    read()
    measure()
    if fetching != nil || published != nil { fetchUpstream() }
  }

  private func show(_ section: OrganizerSection) {
    content.show(section)
    if section == .doctor, published == nil, fetching == nil { fetchUpstream() }
  }

  private func read() {
    reading?.cancel()
    reading = Task { [weak self] in
      let agents = URL.homeDirectory.appending(path: ".agents")
      let scope = await Task.detached { UserScope.read(config: Workspace.configDirectory, state: WorkspaceTrust.configURL, managed: URL(filePath: "/Library/Application Support/ClaudeCode"), agents: agents) }.value
      let installed = await Task.detached { UpstreamCheck.installed(config: Workspace.configDirectory, agents: agents) }.value
      guard let self, !Task.isCancelled else { return }

      disk = scope
      self.installed = installed
      update()
    }
  }

  /// Runs the probe and `claude doctor`, each in the probe's empty folder.
  private func measure() {
    let probeFolder = folder.appending(path: "Probe")

    probe.run(in: probeFolder, installation: installation) { [weak self] replies in
      self?.replies = replies
      self?.update()
    }

    checking?.cancel()
    installationCheck = UserScope.Check(.installationCheck, status: .running)
    checking = Task { [weak self, installation = self.installation] in
      let check: UserScope.Check

      do {
        let found = if let installation { installation } else { try await ClaudeInstallation.locate() }
        check = await TheseusCore.installationCheck(found, in: probeFolder)
      } catch {
        check = UserScope.Check(.installationCheck, status: .failed, reason: .text(error.localizedDescription))
      }

      guard let self, !Task.isCancelled else { return }

      installationCheck = check
      update()
    }
  }

  private func fetchUpstream() {
    fetching?.cancel()
    fetching = Task { [weak self, folder = self.folder] in
      guard let installed = self?.installed else { return }

      let published = await publishedUpstream(installed, cache: folder.appending(path: "Upstream.json"))
      guard let self, !Task.isCancelled else { return }

      self.published = published
      update()
    }
  }

  private func update() {
    guard let disk else { return }

    let scope = disk.merging(replies)
    let running = replies.initialize?.claudeCodeVersion
    let upstream = UpstreamCheck.checks(installed, published: published, running: running, probeFailed: replies.initialize == nil && replies.failure != nil, config: Workspace.configDirectory)
    let order = UserScope.Check.ID.allCases
    let checks = (scope.checks + [installationCheck] + upstream).sorted { order.firstIndex(of: $0.id) ?? 0 < order.firstIndex(of: $1.id) ?? 0 }
    let rows = Dictionary(uniqueKeysWithValues: OrganizerSection.allCases.map { ($0, $0.rows(in: scope)) })
    var counts = rows.filter { $0.key != .overview && $0.key != .doctor }.mapValues(\.count)
    let failing = checks.filter { $0.status == .failed }.count

    if failing > 0 { counts[.doctor] = failing }

    content.show(OrganizerContent.State(rows: rows, checks: checks, baseline: scope.baseline, failure: replies.failure), section: sources.selected)
    sources.show(counts: counts)
  }
}

/// The selected section: Overview's baseline, Doctor's checklist, or a kind's table and detail, with one watermark across both when
/// the kind has no rows.
final class OrganizerContent: NSViewController {
  struct State {
    var rows: [OrganizerSection: [OrganizerRow]]
    var checks: [UserScope.Check]
    var baseline: UserScope.Baseline?
    /// Why the probe failed, shown in place of a baseline it never sent.
    var failure: String?
  }

  private let split = NSSplitViewController()
  private let tablePane = NSViewController()
  private let detail = OrganizerDetail()
  private let placeholder = ViewerPlaceholder()
  private let doctor = OrganizerDoctor()
  private let overview = NSHostingView(rootView: AnyView(EmptyView()))
  private var tables: [OrganizerSection: OrganizerTable] = [:]
  private var state: State?
  private var section = OrganizerSection.overview
  /// Runs for a jump to a section, and to a row in it when one is given.
  var onOpen: (OrganizerSection, String?) -> Void = { _, _ in }

  override func loadView() {
    view = NSView()
    // The panes' first widths, until the split saves its own, give the table room for its columns.
    tablePane.view = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 400))
    detail.view.frame = NSRect(x: 0, y: 0, width: 400, height: 400)

    let list = NSSplitViewItem(contentListWithViewController: tablePane)
    let item = NSSplitViewItem(viewController: detail)

    list.minimumThickness = 300
    item.minimumThickness = 260
    split.splitViewItems = [list, item]
    split.splitView.autosaveName = "Organizer.Content"
    addChild(split)

    for pane in [split.view, placeholder, overview] {
      pane.frame = view.bounds
      pane.autoresizingMask = [.width, .height]
      pane.isHidden = true
      view.addSubview(pane)
    }

    doctor.onSelect = { [unowned self] in if section == .doctor { showDoctorDetail() } }
    doctor.onJump = { [unowned self] item in
      guard let kind = item.kind, let section = OrganizerSection(rawValue: kind.rawValue) else { return }

      onOpen(section, item.row)
    }
  }

  func show(_ state: State, section: OrganizerSection) {
    self.state = state
    show(section)
  }

  func show(_ section: OrganizerSection) {
    self.section = section
    guard let state else { return }

    switch section {
    case .overview: showOverview(state)
    case .doctor: showDoctor(state)
    default: showTable(section, rows: state.rows[section] ?? [])
    }
  }

  /// Selects a row of the shown kind, for a jump from Doctor.
  func select(_ row: String) { tables[section]?.select(row) }

  private func showOverview(_ state: State) {
    split.view.isHidden = true

    if let baseline = state.baseline {
      overview.rootView = AnyView(OrganizerOverview(baseline: baseline) { [unowned self] in onOpen($0, nil) })
      overview.isHidden = false
      placeholder.isHidden = true
    } else if let failure = state.failure {
      placeholder.show(symbol: "exclamationmark.triangle", title: failure)
      overview.isHidden = true
      placeholder.isHidden = false
    } else {
      placeholder.show(symbol: OrganizerSection.overview.symbol, title: String(localized: .organizerMeasuring))
      overview.isHidden = true
      placeholder.isHidden = false
    }
  }

  private func showDoctor(_ state: State) {
    overview.isHidden = true
    placeholder.isHidden = true
    split.view.isHidden = false
    doctor.show(state.checks)
    place(doctor.scroll)
    showDoctorDetail()
  }

  /// An item's row when it has one, so a server shows its form; else its file.
  private func showDoctorDetail() {
    guard let item = doctor.selectedItem else { return detail.show([]) }

    if let kind = item.kind, let section = OrganizerSection(rawValue: kind.rawValue), let row = state?.rows[section]?.first(where: { $0.id == item.row }) { return detail.show([row]) }

    guard let file = item.file else { return detail.showPlaceholder("") }

    detail.show([OrganizerRow(id: file.path, values: [:], file: file)])
  }

  private func showTable(_ section: OrganizerSection, rows: [OrganizerRow]) {
    let table = table(for: section)

    table.show(rows)
    overview.isHidden = true
    placeholder.show(symbol: section.symbol, title: section.emptyTitle)
    placeholder.isHidden = !rows.isEmpty
    split.view.isHidden = rows.isEmpty
    place(table.scroll)
    detail.show(table.selectedRows)
  }

  private func place(_ scroll: NSScrollView) {
    guard scroll.superview !== tablePane.view else { return }

    tablePane.view.subviews.forEach { $0.removeFromSuperview() }
    scroll.frame = tablePane.view.bounds
    scroll.autoresizingMask = [.width, .height]
    tablePane.view.addSubview(scroll)
  }

  private func table(for section: OrganizerSection) -> OrganizerTable {
    if let table = tables[section] { return table }

    let table = OrganizerTable(section: section)

    table.onSelect = { [unowned self, unowned table] in
      if self.section == section { detail.show(table.selectedRows) }
    }
    tables[section] = table
    return table
  }
}

extension AppDelegate {
  @objc func showOrganizer(_ sender: Any?) { OrganizerWindowController.shared.showWindow(sender) }
}

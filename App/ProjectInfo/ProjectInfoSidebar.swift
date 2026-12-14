import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusUI

/// A project window's Info list: where the folder is and its git state, then what a conversation here loads, as a running session
/// reports it: instruction files, MCP servers with their status, skills, commands, subagents, plugins, hooks and permission rules.
/// A click on a row with a file behind it shows that file.
final class ProjectInfoSidebar: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuItemValidation {
  /// Everything the list shows, so a refresh that read the same facts leaves the rows alone.
  private struct Listing: Equatable {
    var facts: ProjectFacts
    var session: SessionFacts?
    var failure: String?
    var servers: [McpServerStatus] = []
    var serverFailure: String?
  }

  var onSelect: (URL) -> Void = { _ in }
  /// A running session of the project to ask, the shown conversation's first; nil while none runs.
  var live: () -> LiveSession? = { nil }
  let outline = NSOutlineView()
  private let project: URL
  /// The settings files a conversation here reads, by the name the CLI gives each as a source, from lowest to highest priority.
  private let settings: KeyValuePairs<String, URL>
  private var sections: [InfoRow] = []
  private var rowsByKey: [String: InfoRow] = [:]
  private var shown: Listing?
  /// Sections the user closed and counted rows the user opened, by key.
  private var closed: Set<String> = []
  private var opened: Set<String> = []
  private var isReloading = false
  private var reading: Task<Void, Never>?

  init(project: URL) {
    self.project = project
    settings = ["userSettings": Workspace.configDirectory.appending(path: "settings.json"), "projectSettings": project.appending(path: ".claude/settings.json"), "localSettings": project.appending(path: ".claude/settings.local.json")]
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectInfoSidebar is built in code") }

  override func loadView() {
    outline.configureSidebar(column: "info", for: self, label: String(localized: .sidebarInfo))
    outline.backgroundColor = .clear
    outline.rowSizeStyle = .default
    outline.target = self
    outline.action = #selector(clickRow(_:))
    outline.menu = NSMenu()
    outline.menu?.addItem(withTitle: String(localized: .menuEditCopy), action: #selector(copy(_:)), keyEquivalent: "").target = self
    view = outline.sidebarScrollView()
  }

  /// Reads the folder, git and the running session again and lists what changed. Called inside `keepCurrent`, so it runs again when the
  /// session's process starts and when a turn starts or ends.
  func refresh() {
    let session = live().flatMap { $0.isRunning && $0.initializeInfo != nil ? $0 : nil }
    _ = session?.state
    reading?.cancel()
    reading = Task { [weak self, project, settings] in
      guard !Task.isCancelled else { return }

      var listing = Listing(facts: await ProjectFacts.read(project, settings: settings.map(\.value)))

      guard !Task.isCancelled else { return }
      guard let session else {
        self?.show(listing)
        return
      }

      async let servers = session.engine.mcpStatus()

      do {
        listing.session = try await SessionFacts.read(session)
      } catch {
        listing.failure = error.localizedDescription
      }

      do {
        listing.servers = try await servers
      } catch {
        listing.serverFailure = error.localizedDescription
      }

      guard !Task.isCancelled else { return }

      self?.show(listing)

      while listing.servers.contains(where: { $0.status == "pending" }) {
        do {
          try await Task.sleep(for: .seconds(2))
          listing.servers = try await session.engine.mcpStatus()
        } catch {
          guard !Task.isCancelled else { return }

          listing.serverFailure = error.localizedDescription
          self?.show(listing)
          return
        }

        guard !Task.isCancelled else { return }

        self?.show(listing)
      }
    }
  }

  func deactivate() { reading?.cancel() }

  isolated deinit { reading?.cancel() }

  private func show(_ listing: Listing) {
    guard listing != shown else { return }

    shown = listing
    let selected = outline.selectedRow < 0 ? nil : (outline.item(atRow: outline.selectedRow) as? InfoRow)?.key
    sections = sections(listing)
    rowsByKey = [:]
    index(sections, under: "")
    isReloading = true
    outline.reloadData()

    for section in sections where !closed.contains(section.key) { outline.expandItem(section) }

    for row in opened.compactMap({ rowsByKey[$0] }) { outline.expandItem(row) }

    isReloading = false
    let row = outline.row(forItem: selected.flatMap { rowsByKey[$0] })
    guard row >= 0 else { return }

    outline.selectRowIndexes([row], byExtendingSelection: false)
  }

  private func index(_ rows: [InfoRow], under parent: String) {
    for row in rows {
      row.key = parent + "/" + row.title
      rowsByKey[row.key] = row
      index(row.children, under: row.key)
    }
  }

  private func sections(_ listing: Listing) -> [InfoRow] {
    let facts = listing.facts
    let none = String(localized: .projectInfoNone)
    var folder = [InfoRow(project.lastPathComponent, caption: String(localized: .projectInfoName)), InfoRow((project.path as NSString).abbreviatingWithTildeInPath, caption: String(localized: .projectInfoLocation), isPath: true), InfoRow(facts.branch ?? String(localized: .projectInfoNotRepository), caption: String(localized: .projectInfoBranch))]

    if facts.branch != nil { folder += [InfoRow(facts.remote ?? none, caption: String(localized: .projectInfoRemote), isPath: true), InfoRow(facts.lastCommit ?? none, caption: String(localized: .projectInfoLastCommit))] }

    var sections = [header(.projectInfoProject, folder)]

    if let failure = listing.failure { sections.append(InfoRow(failure, symbol: "exclamationmark.triangle.fill", tint: .systemYellow)) }

    guard let session = listing.session else { return listing.failure == nil ? sections + [InfoRow(String(localized: .projectInfoNoSession), isDimmed: true)] : sections }

    let instructions = session.instructions.map { InfoRow(shortPath($0), symbol: "doc.text", toolTip: $0, file: URL(filePath: $0), isPath: true) }
    var servers = listing.servers.map { server in
      let (symbol, tint, status): (String, NSColor, String?) = switch server.status {
      case "connected": ("checkmark.circle.fill", .systemGreen, nil)
      case "needs-auth": ("exclamationmark.circle.fill", .systemOrange, String(localized: .projectInfoStatusNeedsAuth))
      case "pending": ("circle.dotted", .secondaryLabelColor, String(localized: .projectInfoStatusPending))
      case "disabled": ("minus.circle", .secondaryLabelColor, String(localized: .projectInfoStatusDisabled))
      default: ("xmark.circle.fill", .systemRed, String(localized: .projectInfoStatusFailed))
      }
      return InfoRow(server.name, trailing: status, symbol: symbol, tint: tint, toolTip: server.error)
    }
    if let failure = listing.serverFailure { servers.append(InfoRow(failure, symbol: "exclamationmark.triangle.fill", tint: .systemYellow)) }

    let skills = session.skills.map { InfoRow($0.name, file: $0.path.map { URL(filePath: $0) }) }
    let commands = session.commands.map { InfoRow($0.name, toolTip: $0.description, file: definition("commands", $0.name)) }
    let agents = session.agents.map { InfoRow($0.name, toolTip: $0.description, file: definition("agents", $0.name)) }
    let plugins = facts.plugins.map { InfoRow(String($0.id.prefix { $0 != "@" }), toolTip: $0.id, file: $0.settings) }
    let hooks = session.hooks.map { InfoRow([$0.event, $0.matcher].filter { !$0.isEmpty }.joined(separator: " "), toolTip: $0.displayText, file: settingsFile($0.source)) }
    let rules = { (behavior: String) in session.permissions.rules.filter { $0.behavior == behavior }.map { InfoRow($0.rule, file: self.settingsFile($0.source), isDimmed: $0.notInEffect == true) } }
    let directories = session.permissions.workspaceDirectories.map { InfoRow(shortPath($0.path), symbol: "folder", toolTip: $0.path, isPath: true) }
    return sections + [
      header(.projectInfoInstructions, instructions.isEmpty ? [InfoRow(none, isDimmed: true)] : instructions),
      header(.projectInfoMcpServers, servers.isEmpty ? [InfoRow(none, isDimmed: true)] : servers),
      header(.projectInfoExtensions, [counted(.projectInfoSkills, skills), counted(.projectInfoCommands, commands), counted(.projectInfoSubagents, agents), counted(.projectInfoPlugins, plugins), counted(.projectInfoHooks, hooks)]),
      header(.projectInfoPermissions, [counted(.projectInfoAllow, rules("allow")), counted(.projectInfoAsk, rules("ask")), counted(.projectInfoDeny, rules("deny")), counted(.projectInfoDirectories, directories)])
    ]
  }

  private func header(_ title: LocalizedStringResource, _ children: [InfoRow]) -> InfoRow {
    let row = InfoRow(String(localized: title), children: children)
    row.isHeader = true
    return row
  }

  private func counted(_ title: LocalizedStringResource, _ children: [InfoRow]) -> InfoRow { InfoRow(String(localized: title), trailing: children.count.formatted(), children: children) }

  /// A path as the list shows it: from the project for a file inside it, else from the home folder.
  private func shortPath(_ path: String) -> String {
    path.hasPrefix(project.path + "/") ? String(path.dropFirst(project.path.count + 1)) : (path as NSString).abbreviatingWithTildeInPath
  }

  /// The Markdown file that defines a command or subagent, in the project's `.claude` folder or the user's.
  private func definition(_ folder: String, _ name: String) -> URL? {
    let path = "\(folder)/\(name.replacing(":", with: "/")).md"
    return [project.appending(path: ".claude"), Workspace.configDirectory].map { $0.appending(path: path) }.first { FileManager.default.fileExists(atPath: $0.path) }
  }

  /// The settings file behind a hook or rule; nil for one from a plugin, managed policy or the session itself.
  private func settingsFile(_ source: String) -> URL? { settings.first { $0.key == source }?.value }

  @objc private func clickRow(_ sender: Any?) {
    guard outline.clickedRow >= 0, let file = (outline.item(atRow: outline.clickedRow) as? InfoRow)?.file else { return }

    onSelect(file)
  }

  /// Copies the right-clicked row's text, or the selected row's from Edit > Copy.
  @objc func copy(_ sender: Any?) {
    let row = outline.clickedRow >= 0 ? outline.clickedRow : outline.selectedRow
    guard let item = outline.item(atRow: row) as? InfoRow else { return }

    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(item.title, forType: .string)
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { menuItem.action != #selector(copy(_:)) || outline.clickedRow >= 0 || outline.selectedRow >= 0 }

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { (item as? InfoRow)?.children.count ?? sections.count }

  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { (item as? InfoRow)?.children[index] ?? sections[index] }

  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? InfoRow)?.children.isEmpty == false }

  func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { (item as? InfoRow)?.isHeader == true }

  func outlineView(_ outlineView: NSOutlineView, selectionIndexesForProposedSelection indexes: IndexSet) -> IndexSet {
    IndexSet(indexes.filter { (outlineView.item(atRow: $0) as? InfoRow)?.isHeader == false })
  }

  func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
    guard let row = item as? InfoRow, !row.isHeader else { return 26 }

    let height = sidebarMetrics(outlineView.effectiveRowSizeStyle).rowHeight
    return row.caption == nil ? height : height + 12
  }

  func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? { (item as? InfoRow)?.title }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    guard let row = item as? InfoRow else { return nil }

    if row.isHeader {
      let cell = outlineView.makeView(withIdentifier: SidebarHeaderCell.identifier, owner: nil) as? SidebarHeaderCell ?? SidebarHeaderCell()
      cell.textField?.stringValue = row.title
      return cell
    }

    let cell = outlineView.makeView(withIdentifier: InfoCell.identifier, owner: nil) as? InfoCell ?? InfoCell()
    cell.show(row)
    return cell
  }

  func outlineViewItemDidExpand(_ notification: Notification) {
    guard !isReloading, let row = notification.userInfo?["NSObject"] as? InfoRow else { return }

    if row.isHeader { closed.remove(row.key) } else { opened.insert(row.key) }
  }

  func outlineViewItemDidCollapse(_ notification: Notification) {
    guard !isReloading, let row = notification.userInfo?["NSObject"] as? InfoRow else { return }

    if row.isHeader { closed.insert(row.key) } else { opened.remove(row.key) }
  }
}

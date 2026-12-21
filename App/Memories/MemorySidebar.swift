import AppKit
import ClaudeEngine
import ClaudeWorkspace
import FolderKit
import TheseusCore
import TheseusUI

/// A row of the memories list.
enum MemoryListRow {
  /// An instruction file a running conversation loaded, or a line saying why none list.
  struct Instruction {
    var title: String
    var file: URL?
    var isFailure = false
  }

  enum ID: Hashable {
    case instruction(String)
    case memory(URL)
  }

  case instruction(Instruction)
  case memory(Memory)

  var id: ID {
    switch self {
    case .instruction(let line): .instruction(line.title)
    case .memory(let memory): .memory(memory.url)
    }
  }
}

/// A project window's memories list: the instruction files a running conversation loaded, then each file of the project's Claude memory, reloaded when
/// the folder changes, narrowed by the filter text and sorted and grouped as the bar's menu picks. A click shows the file; a memory whose conversation
/// is still around links to it.
final class MemorySidebar: SidebarListController<MemoryListRow>, SidebarList, NSMenuItemValidation {
  enum Order: Int, CaseIterable { case name, modified }
  enum Grouping: Int, CaseIterable { case none, type, date }

  private static let instructionCell = NSUserInterfaceItemIdentifier("InstructionCell")
  private static let memoryCell = NSUserInterfaceItemIdentifier("MemoryCell")
  var onSelect: (URL) -> Void = { _ in }
  /// A running session of the project to ask for its instruction files, the shown conversation's first; nil while none runs.
  var live: () -> LiveSession? = { nil }
  var onOpenSession: (Session) -> Void = { _ in }
  /// The session for an id, nil when its transcript is gone.
  var session: (String) -> Session? = { _ in nil }
  private let project: URL
  private let folder: URL
  private let projects: URL
  private var instructions = [MemoryListRow.Instruction(title: String(localized: .memoriesNoSession))]
  private var reading: Task<Void, Never>?
  private var all: [Memory] = []
  private var order = Order(rawValue: UserDefaults.standard.integer(forKey: "MemorySidebarOrder")) ?? .name {
    didSet {
      UserDefaults.standard.set(order.rawValue, forKey: "MemorySidebarOrder")
      relist()
    }
  }
  private var grouping = Grouping(rawValue: UserDefaults.standard.integer(forKey: "MemorySidebarGrouping")) ?? .none {
    didSet {
      UserDefaults.standard.set(grouping.rawValue, forKey: "MemorySidebarGrouping")
      relist()
    }
  }
  private var watch: Task<Void, Never>?
  private let undoStack = UndoManager()

  init(project: URL, projects: URL) {
    self.project = project
    folder = ClaudeConfig.memoryFolder(of: project, in: projects)
    self.projects = projects
    super.init(label: String(localized: .sidebarMemories), empty: String(localized: .memoriesEmpty), opensOn: .click, id: \.id)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("MemorySidebar is built in code") }

  isolated deinit {
    watch?.cancel()
    reading?.cancel()
  }

  var barContent: FilterBarContent? { FilterBarContent(sortMenu: sortMenu) }

  /// Follows the memory folder and the running session's instruction files while the list shows.
  func activate(_ activation: SidebarActivation) {
    activation.onEnd { [weak self] in
      self?.watch?.cancel()
      self?.watch = nil
      self?.reading?.cancel()
    }
    keepCurrent(activation) { [weak self] _ in self?.refreshInstructions() }
    guard watch == nil else { return }

    refreshCells()
    watch = Task { [weak self, folder, projects] in
      for await _ in treeChanges(in: projects, matching: folder) {
        guard !Task.isCancelled else { return }

        let memories = await Task.detached { Memory.all(in: folder) }.value
        guard !Task.isCancelled else { return }

        self?.show(memories)
      }
    }
  }

  /// Asks the running session which instruction files it loaded. Called inside `keepCurrent`, so it runs again when the session's process starts and
  /// when a turn starts or ends.
  private func refreshInstructions() {
    let session = live().flatMap { $0.isRunning && $0.initializeInfo != nil ? $0 : nil }
    _ = session?.state
    reading?.cancel()
    guard let session else { return showInstructions([MemoryListRow.Instruction(title: String(localized: .memoriesNoSession))]) }

    reading = Task { [weak self, project] in
      var rows: [MemoryListRow.Instruction]

      do {
        // The engine's typed context usage leaves out the files, so this reads the reply itself.
        let files = try await session.engine.request("get_context_usage")["memoryFiles"]?.array ?? []
        // The reply names every place the CLI looks, whether or not a file is there.
        rows = files.compactMap { $0["path"]?.string }.filter { FileManager.default.fileExists(atPath: $0) }.map { path in
          let title = path.hasPrefix(project.path + "/") ? String(path.dropFirst(project.path.count + 1)) : (path as NSString).abbreviatingWithTildeInPath
          return MemoryListRow.Instruction(title: title, file: URL(filePath: path))
        }

        if rows.isEmpty { rows = [MemoryListRow.Instruction(title: String(localized: .memoriesNone))] }
      } catch {
        rows = [MemoryListRow.Instruction(title: error.localizedDescription, isFailure: true)]
      }

      guard !Task.isCancelled else { return }

      self?.showInstructions(rows)
    }
  }

  private func showInstructions(_ rows: [MemoryListRow.Instruction]) {
    guard rows.map(\.title) != instructions.map(\.title) else { return }

    instructions = rows
    relist()
  }

  /// Sort By and Group By, for the filter bar.
  private var sortMenu: NSMenu {
    let item = { (title: String, action: Selector, tag: Int) in
      let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
      item.tag = tag
      item.target = self
      return item
    }
    let menu = NSMenu(title: String(localized: .sidebarSortAndGroup))
    menu.items = [.sectionHeader(title: String(localized: .menuViewSortBy)), item(String(localized: .memoriesOrderName), #selector(sortBy(_:)), Order.name.rawValue), item(String(localized: .memoriesOrderModified), #selector(sortBy(_:)), Order.modified.rawValue), .separator(),
      .sectionHeader(title: String(localized: .menuViewGroupBy)), item(SidebarStyle.Grouping.none.title, #selector(groupBy(_:)), Grouping.none.rawValue), item(String(localized: .memoriesGroupingType), #selector(groupBy(_:)), Grouping.type.rawValue), item(String(localized: .memoriesGroupingDate), #selector(groupBy(_:)), Grouping.date.rawValue)]
    return menu
  }

  @objc private func sortBy(_ sender: NSMenuItem) { order = Order(rawValue: sender.tag) ?? order }

  @objc private func groupBy(_ sender: NSMenuItem) { grouping = Grouping(rawValue: sender.tag) ?? grouping }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    switch menuItem.action {
    case #selector(sortBy(_:)): menuItem.state = menuItem.tag == order.rawValue ? .on : .off
    case #selector(groupBy(_:)): menuItem.state = menuItem.tag == grouping.rawValue ? .on : .off
    case #selector(moveFilesToTrash(_:)): return target(menuItem) != nil
    case #selector(undo(_:)):
      menuItem.title = undoStack.undoMenuItemTitle
      return undoStack.canUndo
    case #selector(redo(_:)):
      menuItem.title = undoStack.redoMenuItemTitle
      return undoStack.canRedo
    default: break
    }

    return true
  }

  @objc func undo(_ sender: Any?) { undoStack.undo() }

  @objc func redo(_ sender: Any?) { undoStack.redo() }

  /// The context menu's memory, else the selected one.
  private func target(_ sender: Any?) -> URL? {
    if let url = (sender as? NSMenuItem)?.representedObject as? URL { return url }

    guard case .memory(let memory) = selectedRows.first else { return nil }

    return memory.url
  }

  /// Moves the memory to the Trash and drops its line from the MEMORY.md index; undo puts both back.
  @objc func moveFilesToTrash(_ sender: Any?) {
    guard let url = target(sender) else { return }

    trashMemory(at: url, index: folder.appending(path: "MEMORY.md"))
  }

  private func trashMemory(at url: URL, index: URL) {
    let removal: MemoryIndexRemoval?

    do {
      removal = try MemoryIndexRemoval(removing: url.lastPathComponent, from: String(contentsOf: index, encoding: .utf8))
    } catch CocoaError.fileReadNoSuchFile {
      removal = nil
    } catch {
      _ = presentError(error)
      return
    }

    var trashed: NSURL?

    do {
      try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
    } catch {
      _ = presentError(error)
      return
    }

    FileOperations.didRemove([url])

    var removedEntries: MemoryIndexRemoval?

    if let removal, !removal.isEmpty, write(removal.text, to: index) { removedEntries = removal }

    guard let trashed = trashed as URL? else { return }

    undoStack.registerUndo(withTarget: self) { sidebar in
      do {
        try FileManager.default.moveItem(at: trashed, to: url)
      } catch {
        _ = sidebar.presentError(error)
        return
      }

      sidebar.undoStack.registerUndo(withTarget: sidebar) { $0.trashMemory(at: url, index: index) }

      guard let removedEntries else { return }

      do {
        let current: String

        do {
          current = try String(contentsOf: index, encoding: .utf8)
        } catch CocoaError.fileReadNoSuchFile {
          current = ""
        }

        _ = sidebar.write(removedEntries.restoring(in: current), to: index)
      } catch {
        _ = sidebar.presentError(error)
      }
    }
    undoStack.setActionName(String(localized: .filesMoveToTrash))
  }

  private func write(_ text: String, to url: URL) -> Bool {
    do {
      try text.write(to: url, atomically: true, encoding: .utf8)
      return true
    } catch {
      _ = presentError(error)
      return false
    }
  }

  private func show(_ memories: [Memory]) {
    showsEmpty = memories.isEmpty

    guard memories != all else { return }

    all = memories
    relist()
  }

  /// The instruction files, then the memories the filter text matches in the picked order, under one header, their types or their dates.
  override func sections() -> [Section] {
    var listed = query.isEmpty ? all : all.filter { $0.name.localizedStandardContains(query) || $0.summary.localizedStandardContains(query) }

    if order == .modified { listed.sort { $0.modified > $1.modified } }

    let instructionSection = Section(String(localized: .memoriesInstructions), rows: instructions.map(MemoryListRow.instruction))

    switch grouping {
    case .none: return [instructionSection, Section(String(localized: .sidebarMemories), rows: listed.map(MemoryListRow.memory))]
    case .type:
      return [instructionSection] + (Memory.types + [""]).compactMap { type -> Section? in
        let members = listed.filter { type.isEmpty ? !Memory.types.contains($0.type) : $0.type == type }

        guard let title = members.first?.typeTitle else { return nil }

        return Section(title, rows: members.map(MemoryListRow.memory))
      }
    case .date: return [instructionSection] + dateSections(listed, date: \.modified, byHour: false).map { Section($0.title, rows: $0.items.map(MemoryListRow.memory)) }
    }
  }

  private func originSession(_ memory: Memory) -> Session? { memory.origin.flatMap(session) }

  override func cell(for row: MemoryListRow, shown: NSView?) -> NSView? {
    switch row {
    case .instruction(let line):
      // A path keeps its end when the row is narrow; a line saying why none list reads dimmed.
      let cell = shown as? SidebarRowCell ?? outline.rowCell(Self.instructionCell)
      let isNote = line.file == nil && !line.isFailure

      if line.isFailure {
        cell.show(icon: NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil), tint: .systemYellow)
      } else if isNote {
        cell.show(icon: nil)
      } else {
        cell.show(icon: NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil), tint: .secondaryLabelColor)
      }

      cell.show(title: line.title)
      cell.title.textColor = isNote ? .secondaryLabelColor : .labelColor
      cell.title.lineBreakMode = line.file == nil ? .byTruncatingTail : .byTruncatingMiddle
      cell.toolTip = line.file?.path ?? line.title
      return cell
    case .memory(let memory):
      // A symbol for the memory's type, and a button to the conversation that wrote it while it is around.
      let cell = shown as? SidebarRowCell ?? outline.rowCell(Self.memoryCell) {
        let button = NSButton(image: NSImage(systemSymbolName: "bubble.left.and.bubble.right", accessibilityDescription: String(localized: .memoriesOpenConversation)) ?? NSImage(), target: self, action: #selector(openOrigin(_:)))
        button.isBordered = false
        return button
      }
      let origin = originSession(memory)
      cell.show(icon: NSImage(systemSymbolName: memory.symbol, accessibilityDescription: memory.type), tint: .secondaryLabelColor)
      cell.show(title: memory.name, subtitle: memory.summary)
      cell.trailing?.isHidden = origin == nil
      cell.trailing?.toolTip = origin?.rowTitle
      cell.toolTip = memory.summary.isEmpty ? memory.url.path : memory.summary
      return cell
    }
  }

  @objc private func openOrigin(_ sender: NSButton) {
    guard case .memory(let memory) = row(at: outline.row(for: sender)), let origin = originSession(memory) else { return }

    onOpenSession(origin)
  }

  override func lines(of row: MemoryListRow) -> Int {
    guard case .memory = row else { return 1 }

    return 2
  }

  override func canSelect(_ row: MemoryListRow) -> Bool {
    guard case .instruction(let line) = row else { return true }

    return line.file != nil
  }

  override func open(_ row: MemoryListRow) {
    switch row {
    case .instruction(let line): if let file = line.file { onSelect(file) }
    case .memory(let memory): onSelect(memory.url)
    }
  }

  override func menuItems(for row: MemoryListRow) -> [NSMenuItem] {
    guard case .memory(let memory) = row else { return [] }

    var items: [NSMenuItem] = []

    if let origin = originSession(memory) {
      let item = NSMenuItem(title: String(localized: .memoriesOpenConversation), action: #selector(openConversation(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = origin
      items += [item, .separator()]
    }

    let trash = NSMenuItem(title: String(localized: .filesMoveToTrash), action: #selector(moveFilesToTrash(_:)), keyEquivalent: "")
    trash.target = self
    trash.representedObject = memory.url
    trash.showMenuBarShortcut()
    return items + [trash]
  }

  @objc private func openConversation(_ sender: NSMenuItem) {
    guard let origin = sender.representedObject as? Session else { return }

    onOpenSession(origin)
  }
}

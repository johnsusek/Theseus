import AppKit
import TabKit
import TheseusCore

/// The project's files whose name contains what is typed in the Viewer's address field, as one flat list under it, like the Files
/// sidebar's filter without the folders. The first match is selected: Return opens it, Up past it leaves none selected so Return
/// loads the typed address, and Escape closes the list.
@MainActor
final class AddressFileSearch: NSObject, NSTableViewDataSource, NSTableViewDelegate {
  private let results = SearchResultsPopover(table: PickTableView())
  private var table: PickTableView { results.table }
  private var popover: NSPopover { results.popover }
  private var files: [URL] = []
  private var search: Task<Void, Never>?
  /// The git-ignored paths, read once per edit of the field.
  private var ignored: Task<Set<String>, Never>?
  private weak var strip: TabStrip?
  private var root: () -> URL = { URL(filePath: "/") }
  private var open: (URL) -> Void = { _ in }
  private static let limit = 12

  func attach(to strip: TabStrip, root: @escaping () -> URL, open: @escaping (URL) -> Void) {
    self.strip = strip
    self.root = root
    self.open = open

    table.dataSource = self
    table.delegate = self
    table.onPick = { [unowned self] row in pick(row) }

    strip.onFieldChange = { [unowned self] text in typed(text) }
    strip.fieldCommand = { [unowned self] command in handle(command) }
  }

  private func typed(_ text: String?) {
    search?.cancel()

    guard let text, !text.trimmingCharacters(in: .whitespaces).isEmpty else {
      // Ending the edit forgets the ignored paths, but keeps the list a click in it is about to pick from.
      if text == nil { ignored = nil }

      return popover.close()
    }

    let root = root()
    let query = text.trimmingCharacters(in: .whitespaces)
    let ignored = ignored ?? Task { await gitIgnoredPaths(root: root) }
    self.ignored = ignored

    search = Task { [weak self] in
      do {
        try await Task.sleep(for: .milliseconds(100))
      } catch {
        return
      }

      let skip = await ignored.value
      guard !Task.isCancelled else { return }

      let found = await Task.detached { matchingFiles(query, root: root, ignored: skip) }.value
      guard !Task.isCancelled, let self else { return }

      show(Array(found.prefix(Self.limit)))
    }
  }

  private func show(_ found: [URL]) {
    files = found
    table.reloadData()

    guard !found.isEmpty, let field = strip?.fieldView, field.window != nil else { return popover.close() }

    results.fit(rows: found.count)
    results.select(0)

    if !popover.isShown { popover.show(relativeTo: field.bounds, of: field, preferredEdge: field.isFlipped ? .maxY : .minY) }
  }

  private func handle(_ command: Selector) -> Bool {
    guard popover.isShown else { return false }

    switch command {
    case #selector(NSResponder.moveDown(_:)):
      results.select(min(table.selectedRow + 1, files.count - 1))
    case #selector(NSResponder.moveUp(_:)):
      results.select(table.selectedRow - 1)
    case #selector(NSResponder.insertNewline(_:)):
      guard table.selectedRow >= 0 else { return false }

      pick(table.selectedRow)
    case #selector(NSResponder.cancelOperation(_:)):
      popover.close()
    default:
      return false
    }

    return true
  }

  private func pick(_ row: Int) {
    guard files.indices.contains(row) else { return }

    let url = files[row]
    popover.close()
    strip?.endEditing()
    open(url)
  }

  // MARK: Table

  func numberOfRows(in tableView: NSTableView) -> Int { files.count }

  /// The field keeps the keyboard, so the popover is never key; the selection still draws in the accent color.
  func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { EmphasizedRowView() }

  func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { results.rowHeight }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    let identifier = NSUserInterfaceItemIdentifier("addressFile")
    let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? SearchResultCell ?? SearchResultCell(identifier)
    let url = files[row]
    let base = root().standardizedFileURL.path
    let folder = url.deletingLastPathComponent().standardizedFileURL.path
    let title = NSAttributedString(string: url.lastPathComponent, attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize), .foregroundColor: NSColor.labelColor])

    cell.show(icon: NSWorkspace.shared.icon(forFile: url.path), title: title, detail: folder == base ? "" : String(folder.dropFirst(base.count + 1)))
    return cell
  }
}

/// Picks a row on mouse down, before the click can take the keyboard from the address field and close the list.
private final class PickTableView: NSTableView {
  var onPick: (Int) -> Void = { _ in }

  override func mouseDown(with event: NSEvent) {
    let clicked = row(at: convert(event.locationInWindow, from: nil))

    if clicked >= 0 { onPick(clicked) }
  }
}

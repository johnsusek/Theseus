import AppKit

/// The changed files pull-down: the files git has changes to, in the tree the sidebar shows with Changed Files Only on, narrowed by
/// the filter field's text. Picking a file shows it in the Viewer.
final class ChangedFilesPicker: NSViewController, PullDownList {
  let bar = SidebarFilterBar()
  let list: FileSidebar

  var table: NSTableView { list.outline }

  init(list: FileSidebar) {
    self.list = list
    list.isMenu = true
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ChangedFilesPicker is built in code") }

  override func loadView() {
    addChild(list)
    view = list.view
    list.outline.doubleAction = nil
    list.onRowsChange = { [weak self] in self?.fitPullDown() }
    bar.show(query: "", sortMenu: nil) { nil }
    bar.onQuery = { [unowned list] query in list.query = query }
  }

  func canPick(_ row: Int) -> Bool { list.url(at: row).map { !list.isFolder($0) } == true }

  func pick(_ row: Int) {
    guard let url = list.url(at: row) else { return }

    list.onSelect(url)
  }
}

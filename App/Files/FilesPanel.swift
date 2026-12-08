import AppKit

/// A project window's right sidebar: the file tree over a filter bar whose button narrows the tree to the files git has changes to.
final class FilesPanel: NSViewController {
  let files: FileSidebar
  private let filterBar = SidebarFilterBar()

  init(root: URL, viewSettings: ProjectViewSettings, git: UncommittedFiles) {
    files = FileSidebar(root: root, viewSettings: viewSettings, git: git)
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("FilesPanel is built in code") }

  override func loadView() {
    view = NSView()
    filterBar.translatesAutoresizingMaskIntoConstraints = false
    filterBar.onQuery = { [unowned self] query in files.query = query }
    view.addSubview(filterBar)
    addChild(files)
    files.view.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(files.view)
    NSLayoutConstraint.activate([
      files.view.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      files.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      files.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      files.view.bottomAnchor.constraint(equalTo: filterBar.topAnchor),
      filterBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      filterBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      filterBar.bottomAnchor.constraint(equalTo: view.bottomAnchor)
    ])
    filterBar.show(query: files.query, sortMenu: nil) { [unowned self] in (.toggle(String(localized: .filesChangedOnly), #selector(ProjectSplitController.toggleChangedFiles(_:))), files.viewSettings.changedFilesOnly) }
  }
}

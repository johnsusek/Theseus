import AppKit
import TheseusCore
import TheseusUI

/// A project window's artifacts list: the folders in the project with an `artifact.json` or `applet.json`, then the library's, narrowed by the filter
/// text, the pinned artifacts first under Pinned. Picking a row shows it in the Viewer.
final class ArtifactsSidebar: SidebarListController<LocalArtifact>, SidebarList, LinkSource {
  private static let cellIdentifier = NSUserInterfaceItemIdentifier("artifact")
  var onSelect: (LocalArtifact) -> Void = { _ in }
  /// The artifacts in the library, which every project lists; reading them follows the artifacts' changes.
  var library: () -> [LocalArtifact] = { [] }
  private let discovery: ProjectFiles
  private var project: URL { discovery.project }
  /// Nil until the first search finishes.
  private var all: [LocalArtifact]?
  private var libraryArtifacts: [LocalArtifact] = []

  init(discovery: ProjectFiles, links: SidebarLinks) {
    self.discovery = discovery
    super.init(label: String(localized: .sidebarArtifacts), empty: String(localized: .artifactsEmpty), headers: .flat, opensOn: .selection, links: links, id: \.folder.path)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ArtifactsSidebar is built in code") }

  override var linkProject: URL? { project }

  var selectedFolder: URL? { selectedRows.first?.folder }

  /// The project window the list belongs to, also while it shows in the sidebar window.
  private var host: ProjectWindowController? {
    let controller = view.window?.windowController

    return controller as? ProjectWindowController ?? (controller as? SidebarWindow)?.followed
  }

  override func menuItems(for artifact: LocalArtifact) -> [NSMenuItem] {
    let title = host?.files?.holds(artifact.folder) == true ? String(localized: .artifactMenuShowFolder) : String(localized: .changesReveal)
    let show = NSMenuItem(title: title, action: #selector(showFolder(_:)), keyEquivalent: "")
    show.target = self
    show.representedObject = artifact.folder
    let trash = NSMenuItem(title: String(localized: .filesMoveToTrash), action: #selector(moveFilesToTrash(_:)), keyEquivalent: "")
    trash.target = self
    trash.representedObject = artifact
    trash.showMenuBarShortcut()
    let commands = host?.current?.viewer.artifactCommands.menuItems(folder: artifact.folder) ?? []
    return linkItems(for: artifact) + [.separator(), show] + commands + [.separator(), trash]
  }

  /// The clicked artifact from its context menu, else the selected one for the menu bar's Move to Trash.
  @objc func moveFilesToTrash(_ sender: Any?) {
    let artifact = (sender as? NSMenuItem)?.representedObject as? LocalArtifact ?? selectedRows.first
    guard let artifact, let host else { return }

    Task { [weak self, services = host.services] in
      do {
        try await services.trashArtifact(artifact.folder)
      } catch {
        showError(error, as: String(localized: .appletTrashFailed(name: artifact.manifest.name)), on: self?.view.window)
      }
    }
  }

  @objc private func showFolder(_ sender: NSMenuItem) {
    guard let folder = sender.representedObject as? URL else { return }

    if let host, host.files?.holds(folder) == true {
      host.revealInSidebar(folder)
    } else {
      NSWorkspace.shared.activateFileViewerSelecting([folder])
    }
  }

  var barContent: FilterBarContent? { FilterBarContent() }


  func activate(_ activation: SidebarActivation) {
    keepCurrent(activation) { [weak self] _ in
      guard let self else { return }

      let found = discovery.artifacts
      let foundLibrary = library()
      guard all != found || libraryArtifacts != foundLibrary else { return }

      all = found
      libraryArtifacts = foundLibrary
      showsEmpty = found?.isEmpty == true && foundLibrary.isEmpty
      relist()
    }
    followLinks(activation)
  }

  /// Selects the artifact in `folder`, now or once the search finds it.
  func select(_ folder: String) { select(folder, waits: true) }

  /// Keeps the selected artifact in view.
  override func relist(animated: Bool = false) {
    super.relist(animated: animated)

    if outline.selectedRow >= 0 { outline.scrollRowToVisible(outline.selectedRow) }
  }

  /// The project's artifacts the filter text matches, under a header while the library has some, then the library's.
  override func sections() -> [Section] {
    let library = artifacts(libraryArtifacts, matching: query)
    return [Section(library.isEmpty ? nil : String(localized: .sidebarArtifacts), rows: artifacts(all ?? [], matching: query)), Section(String(localized: .sidebarLibrary), rows: library)]
  }

  override func lines(of artifact: LocalArtifact) -> Int { 2 }

  override func typeSelectTitle(of artifact: LocalArtifact) -> String? { artifact.manifest.name }

  /// The applet's icon or a page's symbol, then the name over the folder as the Files sidebar shows it: from the project, or under an
  /// added folder's name.
  override func cell(for artifact: LocalArtifact, shown: NSView?) -> NSView? {
    let cell = shown as? SidebarRowCell ?? outline.rowCell(Self.cellIdentifier, followsRowSize: true, showsBookmark: true)
    let folder = artifact.folder.path
    var place = (folder as NSString).abbreviatingWithTildeInPath

    if folder == project.path {
      place = "."
    } else if folder.hasPrefix(project.path + "/") {
      place = String(folder.dropFirst(project.path.count + 1))
    } else if let added = discovery.folders.first(where: { folder == $0.path || folder.hasPrefix($0.path + "/") }) {
      place = added.lastPathComponent + folder.dropFirst(added.path.count)
    }

    cell.iconWidth = 24

    if artifact.isApplet {
      cell.show(icon: AppletIcon.image(for: artifact.manifest, points: 24))
    } else {
      cell.show(icon: NSImage(systemSymbolName: "doc.richtext", accessibilityDescription: nil), tint: .secondaryLabelColor)
    }

    cell.show(title: artifact.manifest.name, subtitle: place)
    cell.subtitle.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    cell.subtitle.lineBreakMode = .byTruncatingMiddle
    cell.toolTip = folder
    return cell
  }

  override func open(_ artifact: LocalArtifact) { onSelect(artifact) }
}

extension LocalArtifact: SidebarRow {
  var linkKind: ItemLink.Kind? { .artifact }
  var linkKey: String { folder.standardizedFileURL.path }
  var linkTitle: String { manifest.name }
}

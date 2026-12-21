import AppKit
import TheseusCore
import TheseusUI

/// A project window's artifacts list: the folders in the project with an `artifact.json`, then the library's, narrowed by the filter
/// text, the pinned artifacts first under their own header. Picking a row shows it in the Viewer.
final class ArtifactsSidebar: SidebarListController<LocalArtifact>, SidebarList, LinkSource {
  private static let cellIdentifier = NSUserInterfaceItemIdentifier("artifact")
  var onSelect: (LocalArtifact) -> Void = { _ in }
  /// The artifacts in the library, which every project lists; reading them follows the artifacts' changes.
  var library: () -> [LocalArtifact] = { [] }
  private let discovery: ProjectFiles
  private let pins: LinkStore
  private var project: URL { discovery.project }
  /// Nil until the first search finishes.
  private var all: [LocalArtifact]?
  private var libraryArtifacts: [LocalArtifact] = []

  init(discovery: ProjectFiles, pins: LinkStore) {
    self.discovery = discovery
    self.pins = pins
    super.init(label: String(localized: .sidebarArtifacts), empty: String(localized: .artifactsEmpty), headers: .flat, opensOn: [.selectionChange, .returnKey, .clickSelected], id: \.folder.path)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ArtifactsSidebar is built in code") }

  private func link(_ artifact: LocalArtifact) -> ItemLink { .artifact(artifact.folder, project: project, title: artifact.manifest.name) }

  var selectedFolder: URL? { selectedRows.first?.folder }

  var selectedLinks: [ItemLink] { selectedRows.map(link) }

  override func menuItems(for artifact: LocalArtifact) -> [NSMenuItem] {
    let host = view.window?.windowController as? ProjectWindowController
    let title = host?.files?.holds(artifact.folder) == true ? String(localized: .artifactMenuShowFolder) : String(localized: .changesReveal)
    let show = NSMenuItem(title: title, action: #selector(showFolder(_:)), keyEquivalent: "")
    show.target = self
    show.representedObject = artifact.folder
    let commands = host?.current?.viewer.artifactMenuItems(folder: artifact.folder) ?? []
    return linkMenuItems([link(artifact)]) + [.separator(), show] + commands
  }

  @objc private func showFolder(_ sender: NSMenuItem) {
    guard let folder = sender.representedObject as? URL else { return }

    if let host = view.window?.windowController as? ProjectWindowController, host.files?.holds(folder) == true {
      host.revealInSidebar(folder)
    } else {
      NSWorkspace.shared.activateFileViewerSelecting([folder])
    }
  }

  var barContent: FilterBarContent? { FilterBarContent() }

  /// Brown while the project has artifacts.
  var tint: NSColor? { (discovery.artifacts ?? []).isEmpty ? nil : .systemBrown }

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
    // The pins order the rows, which read their bookmark as the outline makes them, so a change to either relists.
    keepCurrent(activation) { [weak self] _ in
      guard let self else { return }

      _ = pins.bookmarks
      relist()
    }
  }

  /// Selects the artifact in `folder`, now or once the search finds it.
  func select(_ folder: String) { select(folder, waits: true) }

  /// Keeps the selected artifact in view.
  override func relist(animated: Bool = false) {
    super.relist(animated: animated)

    if outline.selectedRow >= 0 { outline.scrollRowToVisible(outline.selectedRow) }
  }

  /// The pinned artifacts, then the project's under a header while something is pinned or the library has artifacts, then the library's.
  override func sections() -> [Section] {
    let pinned = pins.pins(in: project).filter { $0.kind == .artifact }.map(\.key)
    let projectMatches = artifacts(all ?? [], matching: query).map { (artifact: $0, isLibrary: false) }
    let libraryMatches = artifacts(libraryArtifacts, matching: query).map { (artifact: $0, isLibrary: true) }
    let split = pinnedFirst(projectMatches + libraryMatches, pinned: pinned) { $0.artifact.folder.standardizedFileURL.path }
    let rest = split.rest.filter { !$0.isLibrary }.map(\.artifact)
    let libraryRows = split.rest.filter(\.isLibrary).map(\.artifact)
    let restTitle = split.pinned.isEmpty && libraryRows.isEmpty ? nil : String(localized: .sidebarArtifacts)
    return [Section(String(localized: SidebarSection.pinnedTitle), rows: split.pinned.map(\.artifact)), Section(restTitle, rows: rest), Section(String(localized: .sidebarLibrary), rows: libraryRows)]
  }

  override func lines(of artifact: LocalArtifact) -> Int { 2 }

  override func typeSelectTitle(of artifact: LocalArtifact) -> String? { artifact.manifest.name }

  /// The name over the folder as the Files sidebar shows it: from the project, or under Notes.
  override func cell(for artifact: LocalArtifact, shown: NSView?) -> NSView? {
    let cell = shown as? SidebarRowCell ?? outline.rowCell(Self.cellIdentifier, followsRowSize: true, showsBookmark: true)
    let folder = artifact.folder.path
    var place = (folder as NSString).abbreviatingWithTildeInPath

    if folder == project.path {
      place = "."
    } else if folder.hasPrefix(project.path + "/") {
      place = String(folder.dropFirst(project.path.count + 1))
    } else if let notes = discovery.notesFolder?.standardizedFileURL.path, folder == notes || folder.hasPrefix(notes + "/") {
      place = String(localized: .filesNotes) + folder.dropFirst(notes.count)
    }

    cell.show(title: artifact.manifest.name, subtitle: place)
    cell.subtitle.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    cell.subtitle.lineBreakMode = .byTruncatingMiddle
    cell.toolTip = folder
    cell.bookmark.isBookmarked = pins.isBookmarked(.artifact, project: project, key: folder)
    return cell
  }

  override func open(_ artifact: LocalArtifact) { onSelect(artifact) }
}

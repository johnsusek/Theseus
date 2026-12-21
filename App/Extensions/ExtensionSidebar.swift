import AppKit
import TheseusCore
@_spi(Host) import TheseusExtensionKit

/// The sidebar lists of native artifacts in a project window: each list's runner scene filling the list area. A list keeps its page
/// while the window is open, so its state lasts across picks, but only the shown page's view is in the window, since a hidden scene
/// still takes the clicks meant for the one in front.
@MainActor
final class ExtensionSidebar: NSViewController {
  weak var window: ProjectWindowController?
  private let loader: ArtifactRuntime
  private var pages: [MountAddress: ExtensionPage] = [:]
  private(set) var shown: ExtensionPage?
  /// The list's build no longer declares it.
  var onGone: (MountAddress) -> Void = { _ in }
  private static var made = 0

  var loaded: [ExtensionPage] { pages.values.sorted { $0.id < $1.id } }

  init(loader: ArtifactRuntime) {
    self.loader = loader
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ExtensionSidebar is built in code") }

  override func loadView() { view = NSView() }

  func page(withId id: String) -> ExtensionPage? { pages.values.first { $0.id == id } }

  func page(for address: MountAddress) -> ExtensionPage? { pages[address] }

  /// Shows the list at `address`, loading its artifact when the list has no page yet.
  func show(_ address: MountAddress) {
    loadViewIfNeeded()
    guard let page = pages[address] ?? make(address) else { return }
    guard page !== shown else { return }

    shown?.view.removeFromSuperview()
    shown = page
    page.view.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(page.view)
    NSLayoutConstraint.activate([
      page.view.topAnchor.constraint(equalTo: view.topAnchor),
      page.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      page.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      page.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
    ])
  }

  /// Takes the shown list's view out of the window while a built-in list shows.
  func hide() {
    shown?.view.removeFromSuperview()
    shown = nil
  }

  /// Lets go of the pages of lists that are not in `addresses`.
  func keep(_ addresses: Set<MountAddress>) {
    for (address, page) in pages where !addresses.contains(address) {
      if page === shown { hide() }

      page.stop()
      pages[address] = nil
    }
  }

  func removeArtifact(_ artifact: String) {
    keep(Set(pages.keys.filter { $0.artifact != artifact }))
  }

  private func make(_ address: MountAddress) -> ExtensionPage? {
    guard let window else { return nil }
    guard let folder = loader.folder(for: address) else { return nil }

    let loaded = loader.load(folder)
    let list = address.mount
    Self.made += 1
    let page = ExtensionPage(id: "sidebar-\(Self.made)", itemId: address.url.absoluteString, loaded: loaded, surface: .list, item: list, url: address.url.appending(queryItems: [URLQueryItem(name: "surface", value: "list")]), loader: loader) { [weak window] in window }

    page.label = { [weak loaded] in loaded?.lists.first { $0.id == list }?.title }
    page.onGone = { [weak self] in self?.onGone(address) }
    page.view.onOpen = { [weak window] file, line in window?.current?.viewer.show(.file(file, place: line.map(FilePlace.line))) }
    pages[address] = page
    page.start()
    return page
  }
}

/// An artifact's list draws its own field if it wants one, so it has no filter text.
extension ExtensionSidebar: SidebarList {
  var query: String {
    get { "" }
    set {}
  }

  func focus() { view.window?.makeFirstResponder(shown?.view.remote) }

  func activate(_ activation: SidebarActivation) {
    guard case .extensionList(let address) = activation.kind else { return }

    show(address)
    activation.onEnd { [weak self] in self?.hide() }
  }
}

import AppKit
import ClaudeWorkspace
import TheseusCore

/// The mod pane tabs of a Viewer. It follows the conversation's mod surface: a pane the mods show opens its tab, and a pane that
/// leaves the roster closes its tab.
@MainActor
final class ViewerModPages {
  @MainActor private final class Observation {}

  private unowned let viewer: Viewer
  private var pages: [String: ModPanePage] = [:]
  private var pageCount = 0
  private var surface: ModSurface?
  private var observation: Observation?
  /// The pane last shown by the mods, so the roster selects a tab only when that changes.
  private var lastShown: String?
  /// The panes of the last roster, so a pane new to it gets a tab even when a later roster already shows another.
  private var known: Set<String> = []

  init(viewer: Viewer) { self.viewer = viewer }

  func page(for itemId: String) -> ModPanePage? { pages[itemId] }

  func contains(_ address: ModAddress) -> Bool { surface?.pane(address.pane)?.plugin == address.plugin }

  /// Follows a session's surface while its process runs. Started outside the caller's observation, which would otherwise take the
  /// roster's changes for its own.
  func observe(_ session: Session) {
    let observation = Observation()
    self.observation = observation

    Task { @MainActor [weak self, weak session] in
      keepCurrent(observation) { _ in
        guard let self, self.observation === observation else { return }

        let live = session?.live
        let surface = live?.isRunning == true ? live?.mods : nil
        let roster = surface.map { ($0.hasRoster, $0.panes, $0.shownId) }

        Task { @MainActor in
          guard self.observation === observation else { return }

          self.apply(surface, hasRoster: roster?.0 == true, shownId: roster?.2)
        }
      }
    }
  }

  private func apply(_ surface: ModSurface?, hasRoster: Bool, shownId: String?) {
    if surface !== self.surface {
      self.surface = surface
      lastShown = nil
      known = []

      for page in pages.values { page.follow(surface) }
    }

    guard let surface, hasRoster else { return }

    viewer.syncModTabs()

    let open = Set(viewer.modTabs.map(\.address.pane))

    for pane in surface.panes where !known.contains(pane.id) && !open.contains(pane.id) && pane.id != shownId { viewer.show(pane, selecting: false) }

    known = Set(surface.panes.map(\.id))
    guard shownId != lastShown else { return }

    lastShown = shownId
    guard let shownId, let pane = surface.pane(shownId) else { return }

    // A pane the mods show is selected, also when its tab is open behind another.
    let tab = viewer.modTabs.first { $0.address.pane == shownId }?.id

    if tab == nil || tab != viewer.selectedId { viewer.show(pane, selecting: true) }
  }

  /// Makes the pane's page when its tab has none, and tells the mods it shows.
  func activate(_ item: ViewerItem, address: ModAddress) {
    if pages[item.id] == nil {
      viewer.prepareToShowPage()
      pageCount += 1
      let page = ModPanePage(id: "mod-\(pageCount)", itemId: item.id, address: address)

      page.follow(surface)
      pages[item.id] = page
      viewer.viewController.add(page)
    }

    if contains(address), address.pane != lastShown { surface?.show(address.pane) }
  }

  /// The user closed a pane's tab, so the pane closes too, unless the mods already closed it.
  func closePane(_ address: ModAddress) {
    if contains(address) { surface?.close(address.pane) }
  }

  func close(for id: String? = nil) {
    for (itemId, page) in pages where id == nil || itemId == id {
      page.stop()
      viewer.viewController.remove(page)
      pages[itemId] = nil
    }
  }
}

import ClaudeWorkspace
import TheseusCore

/// The mod pane tabs of a Viewer, whose pages its page cache keeps. It follows the mod surface of the conversation on screen: a pane
/// the mods show opens its tab, and a pane that leaves the roster closes its tab, loaded or cold.
@MainActor
final class ViewerModPages: ViewerPageFactory {
  @MainActor private final class Observation {}

  let kinds: [ViewerItem.Kind] = [.mod]
  private unowned let viewer: Viewer
  private var surface: ModSurface?
  private var observation: Observation?
  /// The session whose surface it follows.
  private weak var session: Session?
  /// The pane last shown by the mods, so the roster selects a tab only when that changes.
  private var lastShown: String?
  /// The pane each session's surface last showed, so a conversation coming back on screen selects only what its mods showed since.
  private var shownBySession: [String: (surface: ObjectIdentifier, pane: String?)] = [:]
  /// The panes of the last roster, so a pane new to it gets a tab even when a later roster already shows another.
  private var known: Set<String> = []

  init(viewer: Viewer) { self.viewer = viewer }

  func contains(_ address: ModAddress) -> Bool { surface?.pane(address.pane)?.plugin == address.plugin }

  /// Follows a session's surface while its process runs, unless it follows that session already. Started outside the caller's
  /// observation, which would otherwise take the roster's changes for its own.
  func observe(_ session: Session) {
    guard session !== self.session else { return }

    if let previous = self.session, let surface { shownBySession[previous.id] = (ObjectIdentifier(surface), lastShown) }

    self.session = session
    let observation = Observation()
    self.observation = observation
    let id = session.id

    Task { @MainActor [weak self, weak session] in
      keepCurrent(observation) { _ in
        guard let self, self.observation === observation else { return }

        let live = session?.live
        let surface = live?.isRunning == true ? live?.mods : nil
        let roster = surface.map { ($0.hasRoster, $0.panes, $0.shownId) }

        Task { @MainActor in
          guard self.observation === observation else { return }

          self.apply(surface, of: id, hasRoster: roster?.0 == true, shownId: roster?.2)
        }
      }
    }
  }

  private func apply(_ surface: ModSurface?, of session: String, hasRoster: Bool, shownId: String?) {
    guard !viewer.isClosed else { return }

    if surface !== self.surface {
      self.surface = surface
      known = []
      lastShown = surface.flatMap { surface in shownBySession[session].flatMap { $0.surface == ObjectIdentifier(surface) ? $0.pane : nil } }
      shownBySession[session] = nil

      for page in viewer.pages.loaded.compactMap({ $0 as? ModPanePage }) { page.follow(surface) }
    }

    guard let surface, hasRoster else { return }

    viewer.syncModTabs()

    let open = Set(viewer.modTabs.map(\.address.pane))
    let selects = shownId != lastShown

    for pane in surface.panes where !known.contains(pane.id) && !open.contains(pane.id) && !(selects && pane.id == shownId) { viewer.show(pane, selecting: false) }

    known = Set(surface.panes.map(\.id))
    guard selects else { return }

    lastShown = shownId
    guard let shownId, let pane = surface.pane(shownId) else { return }

    // A pane the mods show is selected, also when its tab is open behind another.
    let tab = viewer.modTabs.first { $0.address.pane == shownId }?.id

    if tab == nil || tab != viewer.selectedId { viewer.show(pane, selecting: true) }
  }

  /// Mounts the pane again for a tab with no page.
  func open(_ item: ViewerItem) {
    guard let address = ModAddress(item.address) else { return }

    let page = ModPanePage(id: "mod-\(viewer.pages.nextId(for: self))", itemId: item.id, address: address)

    page.follow(surface)
    viewer.pages.open(page, by: self)
  }

  /// Tells the mods the pane shows.
  func presented(_ item: ViewerItem) {
    guard let address = ModAddress(item.address), contains(address), address.pane != lastShown else { return }

    surface?.show(address.pane)
  }

  /// The user closed a pane's tab, so the pane closes too, unless the mods already closed it.
  func closePane(_ address: ModAddress) {
    if contains(address) { surface?.close(address.pane) }
  }
}

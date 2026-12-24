/// A loaded page has a stable browser tab ID and can move between Viewer items as it navigates.
@MainActor
public protocol ViewerPage: AnyObject {
  /// The browser tab ID that Claude's browser tools name it by.
  var id: String { get }
  /// The id of the Viewer item it shows now.
  var itemId: String { get }
  /// A count that grows each time the page is shown or driven.
  var lastUsed: Int { get set }
}

/// Owns the loaded pages and tracks which ones may be unloaded. `Page` may be the existential of a protocol that refines
/// `ViewerPage`, which `identity` reads it as.
@MainActor
public final class ViewerPages<Page> {
  /// The loaded pages, in the order they opened.
  public private(set) var loaded: [Page] = []
  private let identity: (Page) -> any ViewerPage
  private var driven: Set<String> = []
  private var pageCounts: [AnyHashable: Int] = [:]
  private var uses = 0

  /// Reads each page as a ``ViewerPage`` through `identity`.
  public init(_ identity: @escaping (Page) -> any ViewerPage) { self.identity = identity }

  /// The id for the next page of `group`, a count of its own that starts at 1.
  public func nextId(in group: AnyHashable = "") -> String {
    let count = pageCounts[group, default: 0] + 1

    pageCounts[group] = count
    return String(count)
  }

  /// Adds `page` to the loaded pages, calls `attach` with it and marks it used.
  public func open(_ page: Page, attach: (Page) -> Void) {
    loaded.append(page)
    attach(page)
    use(page)
  }

  /// The loaded page with the tab ID `id`.
  public func page(withId id: String) -> Page? { loaded.first { identity($0).id == id } }

  /// The most recently used loaded page that shows the item `itemId`.
  public func mostRecent(for itemId: String) -> Page? {
    loaded.filter { identity($0).itemId == itemId }.max { identity($0).lastUsed < identity($1).lastUsed }
  }

  /// Whether `page` is loaded.
  public func contains(_ page: Page) -> Bool { loaded.contains { identity($0) === identity(page) } }

  /// Marks `page` as the most recently used.
  public func use(_ page: Page) {
    uses += 1
    identity(page).lastUsed = uses
  }

  /// Marks `page` as used by a tool in the running turn, which keeps it loaded until ``finishDriving()``.
  public func drive(_ page: Page) {
    driven.insert(identity(page).id)
    use(page)
  }

  /// Lets the pages the turn drove be cooled again. False when it drove none.
  public func finishDriving() -> Bool {
    guard !driven.isEmpty else { return false }

    driven.removeAll()
    return true
  }

  /// The pages to cool among those `among` picks, so that at most `limit` of them stay.
  public func coolingCandidates(shown: Page?, limit: Int = ViewerCooling.limit, among picks: (Page) -> Bool = { _ in true }) -> [Page] {
    let pages = loaded.filter(picks).map { ViewerCooling.Page(id: identity($0).id, lastUsed: identity($0).lastUsed) }
    let ids = ViewerCooling.pagesToCool(pages, shown: shown.map { identity($0).id }, driven: driven, limit: limit)

    return ids.compactMap { page(withId: $0) }
  }

  /// Whether a page that was waiting for its picture still goes cold: only while it is still one to cool, as when no tab used it
  /// again, and never while it is `onScreen`, the page a Viewer on screen shows.
  public func stillToCool(_ page: Page, shown: Page?, onScreen: Page?, limit: Int = ViewerCooling.limit, among picks: (Page) -> Bool = { _ in true }) -> Bool {
    if let onScreen, identity(onScreen) === identity(page) { return false }

    return coolingCandidates(shown: shown, limit: limit, among: picks).contains { identity($0) === identity(page) }
  }

  /// Removes `page` from the loaded pages. False when it was not loaded.
  @discardableResult
  public func remove(_ page: Page) -> Bool {
    guard let index = loaded.firstIndex(where: { identity($0) === identity(page) }) else { return false }

    loaded.remove(at: index)
    driven.remove(identity(page).id)
    return true
  }

  /// Removes every loaded page that shows `itemId`, or every page for nil, calling `beforeRemoving` with each first.
  public func removeAll(for itemId: String? = nil, beforeRemoving: (Page) -> Void) {
    let matches = { (page: Page) in itemId == nil || self.identity(page).itemId == itemId }

    for page in loaded where matches(page) {
      beforeRemoving(page)
      driven.remove(identity(page).id)
    }

    loaded.removeAll(where: matches)
  }
}

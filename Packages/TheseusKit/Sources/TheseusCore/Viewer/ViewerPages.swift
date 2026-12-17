/// A loaded page has a stable browser tab ID and can move between Viewer items as it navigates.
@MainActor
public protocol ViewerPage: AnyObject {
  var id: String { get }
  var itemId: String { get }
  var lastUsed: Int { get set }
}

/// Owns the loaded pages and tracks which ones may be unloaded.
@MainActor
public final class ViewerPages<Page: ViewerPage> {
  public private(set) var loaded: [Page] = []
  private var driven: Set<String> = []
  private var pageCount = 0
  private var uses = 0

  public init() {}

  public func open(_ make: (String) -> Page, attach: (Page) -> Void) -> Page {
    pageCount += 1
    let page = make(String(pageCount))

    loaded.append(page)
    attach(page)
    use(page)
    return page
  }

  public func page(withId id: String) -> Page? { loaded.first { $0.id == id } }

  public func mostRecent(for itemId: String) -> Page? {
    loaded.filter { $0.itemId == itemId }.max { $0.lastUsed < $1.lastUsed }
  }

  public func contains(_ page: Page) -> Bool { loaded.contains { $0 === page } }

  public func use(_ page: Page) {
    uses += 1
    page.lastUsed = uses
  }

  public func drive(_ page: Page) {
    driven.insert(page.id)
    use(page)
  }

  public func finishDriving() -> Bool {
    guard !driven.isEmpty else { return false }

    driven.removeAll()
    return true
  }

  public func coolingCandidates(shown: Page?, limit: Int = ViewerCooling.limit) -> [Page] {
    let pages = loaded.map { ViewerCooling.Page(id: $0.id, lastUsed: $0.lastUsed) }
    let ids = ViewerCooling.pagesToCool(pages, shown: shown?.id, driven: driven, limit: limit)

    return ids.compactMap { page(withId: $0) }
  }

  @discardableResult
  public func remove(_ page: Page) -> Bool {
    guard let index = loaded.firstIndex(where: { $0 === page }) else { return false }

    loaded.remove(at: index)
    driven.remove(page.id)
    return true
  }

  public func removeAll(for itemId: String? = nil, beforeRemoving: (Page) -> Void) {
    let matches = { (page: Page) in itemId == nil || page.itemId == itemId }

    for page in loaded where matches(page) {
      beforeRemoving(page)
      driven.remove(page.id)
    }

    loaded.removeAll(where: matches)
  }
}

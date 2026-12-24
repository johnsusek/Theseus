/// Which live pages a Viewer lets go of. A live page holds a web view and its process, so only a few stay.
public enum ViewerCooling {
  /// The most live pages a Viewer keeps when it can.
  public static let limit = 4

  /// A live page as cooling sees it.
  public struct Page: Equatable {
    /// The page's tab ID.
    public var id: String
    /// A count that grows each time a page is shown or driven.
    public var lastUsed: Int

    public init(id: String, lastUsed: Int) {
      self.id = id
      self.lastUsed = lastUsed
    }
  }

  /// The pages to cool so that at most `limit` stay live, the least recently used first. The page on screen and the pages a tool
  /// used in the running turn stay, even when that leaves more than `limit`.
  public static func pagesToCool(_ live: [Page], shown: String?, driven: Set<String>, limit: Int = limit) -> [String] {
    let spare = live.filter { $0.id != shown && !driven.contains($0.id) }.sorted { $0.lastUsed < $1.lastUsed }

    return spare.prefix(max(0, live.count - limit)).map(\.id)
  }
}

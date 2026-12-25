/// How the Library list draws: an icon grid or rows.
public enum LibraryStyle: Int, CaseIterable, Codable, Sendable {
  case icons, list
}

/// A window's sidebar as the View menu and the lists' sort menus set it: the lists stacked in it, the conversations' sort, grouping and
/// rows, the filter bar, and the library's style.
public struct SidebarChoices: Codable, Equatable, Sendable {
  /// The keys of the lists the sidebar stacks; empty for the conversations alone.
  public var lists: [String] = []
  /// Each stacked list's share of the stack's height, by its key.
  public var listHeights: [String: Double] = [:]
  /// The conversations list's sort, grouping and rows.
  public var sessions = SidebarStyle()
  /// The conversations pull-down's sort and grouping.
  public var picker = SidebarStyle()
  /// Whether the filter bar shows under the list.
  public var showsFilterBar = true
  public var libraryStyle = LibraryStyle.icons

  public init(lists: [String] = [], listHeights: [String: Double] = [:], sessions: SidebarStyle = .standard, picker: SidebarStyle = .standard, showsFilterBar: Bool = true, libraryStyle: LibraryStyle = .icons) {
    self.lists = lists
    self.listHeights = listHeights
    self.sessions = sessions
    self.picker = picker
    self.showsFilterBar = showsFilterBar
    self.libraryStyle = libraryStyle
  }

  /// Every field reads its default here, so choices saved before a field existed keep the rest.
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init()
    lists = try container.decode(.lists, else: lists)
    listHeights = try container.decode(.listHeights, else: listHeights)
    sessions = try container.decode(.sessions, else: sessions)
    picker = try container.decode(.picker, else: picker)
    showsFilterBar = try container.decode(.showsFilterBar, else: showsFilterBar)
    libraryStyle = try container.decode(.libraryStyle, else: libraryStyle)
  }
}

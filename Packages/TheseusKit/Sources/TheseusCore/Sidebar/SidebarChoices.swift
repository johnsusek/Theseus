/// How the Library list draws: an icon grid or rows.
public enum LibraryStyle: Int, CaseIterable, Codable, Sendable {
  case icons, list
}

/// A window's sidebar as the View menu and the lists' sort menus set it: the list picked, the conversations' sort, grouping and rows,
/// the filter bar, and the library's style.
public struct SidebarChoices: Codable, Equatable, Sendable {
  /// The picked list's key; nil for the conversations.
  public var list: String?
  /// The conversations list's sort, grouping and rows.
  public var sessions = SidebarStyle()
  /// The conversations pull-down's sort and grouping.
  public var picker = SidebarStyle()
  /// Whether the filter bar shows under the list.
  public var showsFilterBar = true
  public var libraryStyle = LibraryStyle.icons

  public init(list: String? = nil, sessions: SidebarStyle = .standard, picker: SidebarStyle = .standard, showsFilterBar: Bool = true, libraryStyle: LibraryStyle = .icons) {
    self.list = list
    self.sessions = sessions
    self.picker = picker
    self.showsFilterBar = showsFilterBar
    self.libraryStyle = libraryStyle
  }

  /// Every field reads its default here, so choices saved before a field existed keep the rest.
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(list: try container.decodeIfPresent(String.self, forKey: .list))
    sessions = try container.decode(.sessions, else: sessions)
    picker = try container.decode(.picker, else: picker)
    showsFilterBar = try container.decode(.showsFilterBar, else: showsFilterBar)
    libraryStyle = try container.decode(.libraryStyle, else: libraryStyle)
  }
}

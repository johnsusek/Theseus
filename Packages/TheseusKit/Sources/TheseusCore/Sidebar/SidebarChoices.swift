/// How the Memories list sorts memories.
public enum MemoryOrder: Int, CaseIterable, Codable, Sendable {
  case name, modified
}

/// How the Memories list splits memories into sections.
public enum MemoryGrouping: Int, CaseIterable, Codable, Sendable {
  case none, type, date
}

/// How the Skills list splits skills into sections.
public enum SkillGrouping: Int, CaseIterable, Codable, Sendable {
  case none, source
}

/// How the artifacts list draws: an icon grid or rows.
public enum ArtifactStyle: Int, CaseIterable, Codable, Sendable {
  case icons, list
}

/// A window's sidebar as the View menu and the lists' sort menus set it: the lists stacked in it, the conversations' sort, grouping and
/// rows, the filter bar, and the memories' and skills' sort and grouping.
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
  public var memoryOrder = MemoryOrder.name
  public var memoryGrouping = MemoryGrouping.none
  public var skillGrouping = SkillGrouping.source
  public var artifactStyle = ArtifactStyle.icons

  public init(lists: [String] = [], listHeights: [String: Double] = [:], sessions: SidebarStyle = .standard, picker: SidebarStyle = .standard, showsFilterBar: Bool = true, memoryOrder: MemoryOrder = .name, memoryGrouping: MemoryGrouping = .none, skillGrouping: SkillGrouping = .source, artifactStyle: ArtifactStyle = .icons) {
    self.lists = lists
    self.listHeights = listHeights
    self.sessions = sessions
    self.picker = picker
    self.showsFilterBar = showsFilterBar
    self.memoryOrder = memoryOrder
    self.memoryGrouping = memoryGrouping
    self.skillGrouping = skillGrouping
    self.artifactStyle = artifactStyle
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
    memoryOrder = try container.decode(.memoryOrder, else: memoryOrder)
    memoryGrouping = try container.decode(.memoryGrouping, else: memoryGrouping)
    skillGrouping = try container.decode(.skillGrouping, else: skillGrouping)
    artifactStyle = try container.decode(.artifactStyle, else: artifactStyle)
  }
}

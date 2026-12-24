import CoreGraphics

/// A project window as it was last seen: its project, the session it showed once that had a turn, its frame, the panes it shows and
/// its sidebar.
public struct WindowState: Codable, Equatable, Sendable {
  /// The project folder's path.
  public var project: String
  /// The id of the session it shows, nil for a new conversation.
  public var session: String?
  /// Empty for a window that has never been on screen, which opens at its default size.
  public var frame: CGRect
  /// Whether the sidebar is open.
  public var showsSidebar = true
  /// The right panel is open, on the Viewer or the Activity list.
  public var showsViewer = false
  /// The right panel shows the Activity list in place of the Viewer.
  public var showsActivity = false
  /// Whether the jump bar shows above the transcript.
  public var showsJumpBar = false
  /// Whether the history bar shows.
  public var showsHistoryBar = false
  /// Whether the bottom panel of servers and terminals is open.
  public var showsBottomPanel = false
  /// Long lines of a file's source wrap in the Viewer.
  public var wrapsLines = true
  /// What the sidebar lists and how.
  public var sidebar = SidebarChoices()

  public init(project: String, session: String? = nil, frame: CGRect = .zero) {
    self.project = project
    self.session = session
    self.frame = frame
  }

  /// Every field with a default reads it here, so a window saved before the field existed keeps the rest of its state.
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(project: try container.decode(String.self, forKey: .project), session: try container.decodeIfPresent(String.self, forKey: .session), frame: try container.decode(.frame, else: .zero))
    showsSidebar = try container.decode(.showsSidebar, else: showsSidebar)
    showsViewer = try container.decode(.showsViewer, else: showsViewer)
    showsActivity = try container.decode(.showsActivity, else: showsActivity)
    showsJumpBar = try container.decode(.showsJumpBar, else: showsJumpBar)
    showsHistoryBar = try container.decode(.showsHistoryBar, else: showsHistoryBar)
    showsBottomPanel = try container.decode(.showsBottomPanel, else: showsBottomPanel)
    wrapsLines = try container.decode(.wrapsLines, else: wrapsLines)
    sidebar = try container.decode(.sidebar, else: sidebar)
  }
}

extension KeyedDecodingContainer {
  /// The value under `key`, or `fallback` when a value saved before the key existed lacks it.
  package func decode<Value: Decodable>(_ key: Key, else fallback: Value) throws -> Value { try decodeIfPresent(Value.self, forKey: key) ?? fallback }
}

/// `frame` when part of it is on one of `screens`, the screens' visible frames, else empty, so a window saved on a display that has
/// since gone opens where a new window would.
public func onScreen(_ frame: CGRect, screens: [CGRect]) -> CGRect { screens.contains { $0.intersects(frame) } ? frame : .zero }

/// The project windows a relaunch or a new window starts from: the open ones front to back as last saved, and the last state of each
/// project's closed window, most recently closed first.
public struct SavedWindows: Codable, Equatable, Sendable {
  /// How many closed windows are kept, one per project.
  public static let closedLimit = 50
  /// The open windows, front to back.
  public var open: [WindowState] = []
  /// Each project's last closed window, most recently closed first.
  public var closed: [WindowState] = []

  public init(open: [WindowState] = [], closed: [WindowState] = []) {
    self.open = open
    self.closed = closed
  }

  /// Keeps `state` as its project's closed window in place of an older one, and drops the oldest past the limit.
  public mutating func close(_ state: WindowState) {
    closed = Array(([state] + closed.filter { $0.project != state.project }).prefix(Self.closedLimit))
  }

  /// What a new window of `project` starts as, given `front`, the open windows' states front to back: a copy of the project's front
  /// window, else the project's last closed window, else a copy of the front window or the last closed one of any project. It shows no
  /// session, and a copy leaves the bottom panel closed, since its rows are its own window's.
  public func start(for project: String, front: [WindowState]) -> WindowState {
    var state = WindowState(project: project)

    if let shown = front.first(where: { $0.project == project }) {
      state = shown
      state.showsBottomPanel = false
    } else if let last = closed.first(where: { $0.project == project }) {
      state = last
    } else if let recent = front.first ?? closed.first {
      state = recent
      state.showsBottomPanel = false
    }

    state.project = project
    state.session = nil
    return state
  }
}

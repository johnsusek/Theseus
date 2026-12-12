import CoreGraphics

/// A project window as the placement rule sees it.
public struct PlacedWindow: Equatable {
  /// The paths of the projects it holds.
  public var projects: [String]
  public var shown: String
  /// It holds more than one project.
  public var collects: Bool
  public var isLoneScratch = false

  public init(projects: [String], shown: String, collects: Bool, isLoneScratch: Bool = false) {
    self.projects = projects
    self.shown = shown
    self.collects = collects
    self.isLoneScratch = isLoneScratch
  }
}

/// Where a project something asks for goes.
public enum Placement: Equatable {
  /// The window at this index, which holds the project, shows it.
  case select(Int)
  /// The window at this index takes the project as one more row.
  case add(Int)
  case newWindow
}

/// The rule for placing `project` among `windows`, front to back: a window showing it, else a window holding it, else the main
/// window when it collects, else a new window. Lone Scratch windows take no part. `preferred` wins when it holds the project.
public func placement(of project: String, in windows: [PlacedWindow], preferred: Int? = nil) -> Placement {
  let eligible = windows.indices.filter { !windows[$0].isLoneScratch }

  if let preferred, eligible.contains(preferred), windows[preferred].projects.contains(project) { return .select(preferred) }

  if let showing = eligible.first(where: { windows[$0].shown == project }) { return .select(showing) }

  if let holding = eligible.first(where: { windows[$0].projects.contains(project) }) { return .select(holding) }

  if let main = windows.indices.first, windows[main].collects, !windows[main].isLoneScratch { return .add(main) }

  return .newWindow
}

/// A project window open at quit: its projects in sidebar order, each with the session it last showed once that had a turn, the one on
/// screen, the paths of its closed project rows, its filters, whether it is a lone Scratch window, and its frame.
public struct SavedWindow: Codable, Equatable {
  public struct Project: Codable, Equatable {
    public var path: String
    public var session: String?

    public init(path: String, session: String? = nil) {
      self.path = path
      self.session = session
    }
  }

  public var projects: [Project]
  public var shown: String
  public var collapsed: [String]
  public var messageAge: Int?
  public var changedFilesOnly: Bool
  public var isLoneScratch: Bool
  public var frame: CGRect

  public init(projects: [Project], shown: String, collapsed: [String] = [], messageAge: Int? = nil, changedFilesOnly: Bool = false, isLoneScratch: Bool = false, frame: CGRect) {
    self.projects = projects
    self.shown = shown
    self.collapsed = collapsed
    self.messageAge = messageAge
    self.changedFilesOnly = changedFilesOnly
    self.isLoneScratch = isLoneScratch
    self.frame = frame
  }
}

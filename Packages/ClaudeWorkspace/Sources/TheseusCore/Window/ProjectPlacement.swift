import CoreGraphics

/// A project window as the placement rule sees it.
public struct PlacedWindow: Equatable {
  /// The paths of the projects it holds.
  public var projects: [String]
  public var shown: String
  /// It shows its projects column or holds more than one project.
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

/// A project window open at quit: its projects in column order, each with the session it last showed once that had a turn, the one on
/// screen, whether the column showed, and its frame.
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
  public var showsProjects: Bool
  public var frame: CGRect

  public init(projects: [Project], shown: String, showsProjects: Bool, frame: CGRect) {
    self.projects = projects
    self.shown = shown
    self.showsProjects = showsProjects
    self.frame = frame
  }
}

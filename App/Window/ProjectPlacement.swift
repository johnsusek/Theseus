import CoreGraphics

/// A project window as the placement rule sees it.
struct PlacedWindow: Equatable {
  /// The paths of the projects it holds.
  var projects: [String]
  var shown: String
  /// It shows its projects column or holds more than one project.
  var collects: Bool
  var isLoneScratch = false
}

/// Where a project something asks for goes.
enum Placement: Equatable {
  /// The window at this index, which holds the project, shows it.
  case select(Int)
  /// The window at this index takes the project as one more row.
  case add(Int)
  case newWindow
}

/// The rule for placing `project` among `windows`, front to back: a window showing it, else a window holding it, else the main
/// window when it collects, else a new window. Lone Scratch windows take no part. `preferred` wins when it holds the project.
func placement(of project: String, in windows: [PlacedWindow], preferred: Int? = nil) -> Placement {
  let eligible = windows.indices.filter { !windows[$0].isLoneScratch }

  if let preferred, eligible.contains(preferred), windows[preferred].projects.contains(project) { return .select(preferred) }

  if let showing = eligible.first(where: { windows[$0].shown == project }) { return .select(showing) }

  if let holding = eligible.first(where: { windows[$0].projects.contains(project) }) { return .select(holding) }

  if let main = windows.indices.first, windows[main].collects, !windows[main].isLoneScratch { return .add(main) }

  return .newWindow
}

/// A project window open at quit: its projects in column order, each with the session it last showed once that had a turn, the one on
/// screen, whether the column showed, and its frame.
struct SavedWindow: Codable, Equatable {
  struct Project: Codable, Equatable {
    var path: String
    var session: String?
  }

  var projects: [Project]
  var shown: String
  var showsProjects: Bool
  var frame: CGRect
}

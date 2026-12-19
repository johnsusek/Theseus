import CoreGraphics

/// A project window open at quit: its project, the session it showed once that had a turn, its frame, and whether its Activity panel showed.
public struct SavedWindow: Codable, Equatable {
  public var project: String
  public var session: String?
  public var frame: CGRect
  public var showsActivity: Bool?

  public init(project: String, session: String? = nil, frame: CGRect, showsActivity: Bool = false) {
    self.project = project
    self.session = session
    self.frame = frame
    self.showsActivity = showsActivity
  }
}

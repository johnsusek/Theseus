import CoreGraphics

/// A project window open at quit: its project, the session it showed once that had a turn, and its frame.
public struct SavedWindow: Codable, Equatable {
  public var project: String
  public var session: String?
  public var frame: CGRect

  public init(project: String, session: String? = nil, frame: CGRect) {
    self.project = project
    self.session = session
    self.frame = frame
  }
}

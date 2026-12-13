import CoreGraphics

/// A project window open at quit: its project, the session it showed once that had a turn, its frame, and whether its Viewer sat above
/// the conversation.
public struct SavedWindow: Codable, Equatable {
  public var project: String
  public var session: String?
  public var frame: CGRect
  public var stacksViewer: Bool?

  public init(project: String, session: String? = nil, frame: CGRect, stacksViewer: Bool = false) {
    self.project = project
    self.session = session
    self.frame = frame
    self.stacksViewer = stacksViewer
  }
}

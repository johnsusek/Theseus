import AppKit

/// The Artifacts row's pane: placeholder until it is built.
final class ProjectsArtifactsPane: NSViewController, ProjectsPane {
  unowned let app: AppDelegate

  init(app: AppDelegate) {
    self.app = app
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectsArtifactsPane is built in code") }

  override func loadView() { view = NSView() }

  var badge: Int? { nil }

  var subtitle: String { "" }

  func find(_ text: String) {}
}

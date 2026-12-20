import AppKit

/// The pane of Skills, Memories, Instructions, Plugins and MCP Servers: placeholder until it is built.
final class ProjectsConfigPane: NSViewController, ProjectsPane {
  unowned let app: AppDelegate
  let section: ProjectsSection

  init(app: AppDelegate, section: ProjectsSection) {
    self.app = app
    self.section = section
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectsConfigPane is built in code") }

  override func loadView() { view = NSView() }

  var badge: Int? { nil }

  var subtitle: String { "" }

  func find(_ text: String) {}
}

import AppKit

/// The Doctor row's pane: placeholder until it is built.
final class ProjectsDoctorPane: NSViewController, ProjectsPane {
  unowned let app: AppDelegate
  /// Show in <List>: picks the section that holds what a problem is about.
  var onShow: (ProjectsSection) -> Void = { _ in }

  init(app: AppDelegate) {
    self.app = app
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectsDoctorPane is built in code") }

  override func loadView() { view = NSView() }

  var badge: Int? { nil }

  var subtitle: String { "" }

  func find(_ text: String) {}
}

import AppKit
import ClaudeWorkspace

/// What the controllers working in one window share: its project, servers, bottom panel and conversations, and the app's services. The
/// window controller makes it once and holds it, and reads its servers, panel and navigator from it. It holds those strongly, since none
/// of them holds it, and the controller weakly, so a controller that keeps the context does not keep a closed window's controller alive.
@MainActor
final class WindowContext {
  let project: URL
  let services: AppServices
  let servers: WindowServers
  let panel: BottomPanel
  let navigator: ConversationNavigator
  /// The window's controller, set once it is made. Read only to name the window to a `WindowRegistry` call, to reach its `NSWindow`, or to
  /// lay its sidebar out again.
  weak var controller: ProjectWindowController?

  init(project: URL, services: AppServices, servers: WindowServers, panel: BottomPanel, navigator: ConversationNavigator) {
    self.project = project
    self.services = services
    self.servers = servers
    self.panel = panel
    self.navigator = navigator
  }

  /// The workspace's record of the project, nil until the project has a session or a folder.
  var workspaceProject: Project? { services.workspace.projects.first { $0.path.standardizedFileURL.path == project.path } }
}

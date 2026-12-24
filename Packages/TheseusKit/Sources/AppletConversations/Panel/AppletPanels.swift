import AppKit
import AppletHost
import ClaudeEngine
import ClaudeWorkspace
import ConversationKit
import TheseusCore
import TheseusUI

/// Each applet's panel, by library id, made the first time it shows and closed when the applet quits. A panel shows when the person
/// presses the applet's Claude button, when an empty applet connects and when one of the applet's conversations asks a question. It hides
/// on Esc and the close button, and while another app is in front, which the applet's shell reports.
@MainActor
final class AppletPanels {
  private unowned let agent: AppletAgent
  private var panels: [String: AppletPanelController] = [:]
  /// The panels the person has not hidden, which come back when their applet is active again.
  private var wanted: Set<String> = []
  /// Each applet's last reported key window frame and whether it is active, by library id.
  private var applets: [String: (active: Bool, frame: NSRect)] = [:]

  init(agent: AppletAgent) { self.agent = agent }

  /// The sessions each panel shows, which stay running while idle longer than hidden ones.
  var shownSessions: [Session] { panels.values.compactMap { $0.window?.isVisible == true ? $0.current?.session : nil } }

  /// The applet's panel, made with its newest conversation, or a blank one, the first time.
  func panel(for folder: URL) -> AppletPanelController {
    let folder = folder.standardizedFileURL
    let id = AppletBundle.id(of: folder)

    if let panel = panels[id] { return panel }

    let panel = AppletPanelController(agent: agent, folder: folder)
    let project = agent.workspace.projects.first { $0.path.standardizedFileURL == folder }
    let newest = project?.rootSessions.filter { $0.agent == nil && !$0.isArchived }.max { $0.updatedAt < $1.updatedAt }

    panel.onHide = { [weak self] in self?.hide(id) }
    panels[id] = panel
    panel.show(ConversationController(host: panel, session: newest))
    return panel
  }

  /// The applet's panel, if it was made.
  func open(for folder: URL) -> AppletPanelController? { panels[AppletBundle.id(of: folder.standardizedFileURL)] }

  /// Shows the applet's panel and gives it the keyboard; the first time beside `frame`, the applet's key window.
  func show(_ folder: URL, beside frame: NSRect? = nil) {
    let id = AppletBundle.id(of: folder)
    let panel = panel(for: folder)

    wanted.insert(id)
    panel.open(beside: frame ?? applets[id]?.frame ?? .zero)
    agent.sessions.refreshCards(for: folder)
  }

  /// Shows `session`'s conversation in its applet's panel.
  func show(_ session: Session) {
    guard let folder = session.project?.path else { return NSSound.beep() }

    let panel = panel(for: folder)

    panel.show(panel.conversation(for: session))
    show(folder)
  }

  /// Esc or the close button: the panel stays hidden until it is asked for again.
  func hide(_ id: String) {
    wanted.remove(id)
    panels[id]?.window?.orderOut(nil)
  }

  /// The shell's report: the panel follows its applet to the front and away.
  func activated(_ folder: URL, active: Bool, frame: NSRect) {
    let id = AppletBundle.id(of: folder)

    applets[id] = (active, frame.isEmpty ? applets[id]?.frame ?? .zero : frame)

    guard let window = panels[id]?.window else { return }

    if !active { return window.orderOut(nil) }

    if wanted.contains(id), !window.isVisible { window.orderFrontRegardless() }
  }

  /// The applet's process ended, so its panel closes with its conversations until the applet opens again.
  func ended(_ folder: URL) {
    let id = AppletBundle.id(of: folder)

    applets[id] = nil
    wanted.remove(id)
    panels.removeValue(forKey: id)?.closeAll()
  }

  /// Add to Dock: forks the conversation that last showed the applet into it, shows the fork in the panel and asks it to write CLAUDE.md.
  func startDocked(_ folder: URL, forking transcript: URL, settings: SessionSettings) async {
    let fork: Session

    do {
      fork = try await agent.workspace.forkLatest(transcript: transcript, in: folder, settings: settings, configure: SessionOptions.configureLaunch)
    } catch {
      log.error("Add to Dock: fork of \(transcript.path, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
      show(folder)
      showError(error, as: String(localized: .appletDockConversationFailed), on: panel(for: folder).window)
      return
    }

    let panel = panel(for: folder)
    let conversation = panel.conversation(for: fork)

    panel.show(conversation)
    show(folder)
    conversation.send(String(localized: .appletDockPrompt))
  }
}

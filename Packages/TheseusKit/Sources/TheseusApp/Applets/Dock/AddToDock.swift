import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore

extension AppServices {
  /// Moves the applet into the library, opens it in the Dock, closes what showed the old folder, and starts the applet's first conversation
  /// as a fork of the one that last showed the applet, which is asked to write CLAUDE.md. An applet no conversation showed gets no
  /// conversation.
  func addToDock(_ folder: URL) async throws {
    let source = sessionStores.shownApplets.session(for: folder).flatMap { workspace.session($0) }
    let applet = LocalArtifact.id(for: folder)
    let kept = try await appletProcesses.addToDock(folder)

    sessionStores.shownApplets.forget(folder)

    for conversation in windows.conversations { conversation.viewer.closeApplet(applet) }
    for window in Set(windows.all + windows.conversations.map(\.projectWindow)) { window.split.container?.removeApplet(applet) }

    guard let source else { return }

    do {
      _ = try await workspace.forkLatest(source, in: kept, configure: SessionOptions.configureLaunch)
    } catch {
      log.error("Add to Dock: fork of \(source.id, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
      presentAppletError(error, as: String(localized: .appletDockConversationFailed))
      return
    }

    appletPanels.show(kept)
    appletPanels.panel(for: kept).current?.send(String(localized: .appletDockPrompt))
  }
}

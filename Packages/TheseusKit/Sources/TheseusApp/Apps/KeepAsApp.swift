import AppKit
import ClaudeWorkspace
import TheseusCore

extension AppServices {
  /// Moves the artifact into the library as an app, opens it, closes what showed the old folder, and starts the app's first conversation
  /// as a fork of the one that last showed the artifact, which is asked to write CLAUDE.md. An artifact no conversation showed gets no
  /// conversation.
  func keepAsApp(_ folder: URL) async throws {
    let source = sessionStores.shownArtifacts.session(for: folder).flatMap { workspace.session($0) }
    let artifact = LocalArtifact.id(for: folder)
    let kept = try await appHost.keep(folder)

    sessionStores.shownArtifacts.forget(folder)

    for conversation in windows.conversations { conversation.viewer.closeArtifact(artifact) }
    for window in Set(windows.all + windows.conversations.map(\.host)) { window.split.container?.removeArtifact(artifact) }

    guard let source else { return }

    do {
      _ = try await workspace.forkLatest(source, in: kept, configure: GeneralSettings.configureLaunch)
    } catch {
      log.error("Keep as App: fork of \(source.id, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
      presentAppError(error, as: String(localized: .appKeepConversationFailed))
      return
    }

    appPanels.show(kept)
    appPanels.panel(for: kept).current?.send(String(localized: .appKeepPrompt))
  }
}

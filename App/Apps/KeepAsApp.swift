import AppKit
import ClaudeWorkspace
import TheseusCore

/// Keep as App, on a native artifact's tab menu and in the Project menu.
extension Viewer {
  /// The folder Keep as App would keep: the artifact of the tab the menu opened on, or of the tab selected for the menu bar.
  func keepFolder(_ sender: Any?) -> URL? {
    let represented = (sender as? NSMenuItem)?.representedObject

    if let folder = represented as? URL { return folder }
    if let id = represented as? String { return item(id).flatMap(appFolder) }

    return isVisible ? selected.flatMap(appFolder) : nil
  }

  func canKeepAsApp(_ folder: URL) -> Bool {
    let host = conversation.host

    return KeepAsApp.isOffered(folder, project: host.project, isVouched: host.app.extensionLoader.trust.isVouched(folder))
  }

  @objc func keepAsApp(_ sender: Any?) {
    guard let folder = keepFolder(sender), canKeepAsApp(folder) else { return }

    let app = conversation.host.app
    let window = conversation.window

    Task {
      do {
        try await app.keepAsApp(folder)
      } catch {
        showError(error, as: String(localized: .appKeepFailed), on: window)
      }
    }
  }
}

extension AppDelegate {
  /// Moves the artifact into the library as an app, opens it, closes what showed the old folder, and starts the app's first conversation
  /// as a fork of the one that last showed the artifact, which is asked to write CLAUDE.md. An artifact no conversation showed gets no
  /// conversation.
  func keepAsApp(_ folder: URL) async throws {
    let source = shownArtifacts.session(for: folder).flatMap { workspace.session($0) }
    let artifact = LocalArtifact.id(for: folder)
    let kept = try await appHost.keep(folder)

    shownArtifacts.forget(folder)

    for conversation in conversations { conversation.viewer.closeArtifact(artifact) }
    for window in Set(windows + conversations.map(\.host)) { window.split.container?.removeArtifact(artifact) }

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

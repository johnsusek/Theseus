import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore

extension AppServices {
  /// Moves the applet into the library, keeping the person's vouch for it, closes what showed the old folder, and has the agent open it
  /// in the Dock. The agent forks the conversation that last showed the applet into the applet's panel and asks the fork to write
  /// CLAUDE.md; an applet no conversation showed gets no conversation.
  func addToDock(_ folder: URL) async throws {
    let folder = LocalArtifact.canonicalFolder(folder)
    let source = sessionStores.shownApplets.session(for: folder).flatMap { workspace.session($0) }
    let applet = LocalArtifact.id(for: folder)
    var kept = folder

    // A library entry stays where it is and keeps its approval; only its process in Theseus ends.
    if LocalArtifacts.isInLibrary(folder) {
      applets.stop(ArtifactRegistry.key(for: folder))
    } else {
      let sources = applets.trust.vouchedSources(of: folder)

      kept = try AddToDock.move(folder)
      applets.forgetApplet(folder)

      if let sources { try applets.trust.vouchForApplet(kept, sources: sources) }
    }

    sessionStores.shownApplets.forget(folder)

    for conversation in windows.conversations { conversation.viewer.closeApplet(applet) }
    for window in Set(windows.all + windows.conversations.map(\.projectWindow)) { window.split.container?.removeApplet(applet) }

    let transcript: URL? = if let source { await workspace.transcriptFile(of: source) } else { nil }

    try await appletProcesses.dock(kept, forking: transcript, settings: source?.settings ?? SessionSettings())
  }
}

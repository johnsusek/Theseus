import Foundation
import TheseusCore

/// Each applet's versions: saved when a turn starts on a changed folder and when it ends, when the applet quits with changes and before a
/// restore. The applet's File > Revert To lists the newest and restores one, and Edit Prompt restores the version from before the edited
/// turn. Git runs one command at a time for each applet.
extension DockHost {
  /// Saves the folder of the applet `id` names as a version when it changed, as a turn in one of its conversations starts or ends.
  package func commit(_ id: String, _ message: String, prompt: String? = nil) async throws { await commit(try applet(id), message, prompt: prompt) }

  /// Saves the applet's folder as a version when it changed, then lists the versions in the applet's menu again.
  func commit(_ applet: DockApplet, _ message: String, prompt: String? = nil) async {
    let folder = applet.folder

    do {
      try await queued(applet) { try await AppletVersions(folder: folder).commit(message, prompt: prompt) }
    } catch {
      log.error("Version of \(folder.path, privacy: .public) not saved: \(error.localizedDescription, privacy: .public)")
    }

    await sendVersions(applet)
  }

  /// File > Revert To: restores a version the menu lists, which saves the state before it first.
  func revert(_ applet: DockApplet, to id: String) {
    guard applet.listedVersions.contains(id) else { return log.error("Revert to \(id, privacy: .public) is not a listed version") }

    Task {
      do {
        try await restore(applet, to: id)
      } catch {
        log.error("Applet \(applet.id, privacy: .public) not restored: \(error.localizedDescription, privacy: .public)")
        applet.runner?.showProblem(AppletHostText.restoreFailed, detail: error.localizedDescription)
      }
    }
  }

  /// Edit Prompt: puts the folder back as it was before the turn of the first of `prompts`, message uuids in turn order, that saved a
  /// version. Does nothing when none did.
  package func restore(_ id: String, before prompts: [String]) async throws {
    let applet = try applet(id)
    let folder = applet.folder
    guard let version = try await queued(applet, { try await AppletVersions(folder: folder).version(before: Set(prompts)) }) else { return }

    try await restore(applet, to: version.id)
  }

  private func restore(_ applet: DockApplet, to id: String) async throws {
    let folder = applet.folder
    let key = ArtifactRegistry.key(for: folder)
    let wasVouched = decisions.readable?.isVouched(folder) ?? false

    try await queued(applet) { try await AppletVersions(folder: folder).restore(id) }

    // The person chose the version, so an applet they vouched for keeps the vouch with the sources it brings back.
    if wasVouched {
      let sources = try LocalArtifact.sourceHashes(in: folder)
      guard decisions.edit({ $0.artifacts[key, default: .init()].vouch = sources }) else { throw ToolFailure(decisions.notice ?? "The applet's record could not be saved.") }
    }

    // A restore during a turn rebuilds too, since the person asked for it.
    if applet.runner != nil {
      do {
        _ = try await settle(applet.id, evenIfHeld: true)
      } catch {
        log.error("Applet \(folder.path, privacy: .public) not rebuilt after a restore: \(error.localizedDescription, privacy: .public)")
      }
    }

    await resendData(applet)
    await sendVersions(applet)
  }

  /// Lists the newest versions in the applet's File > Revert To.
  func sendVersions(_ applet: DockApplet) async {
    let folder = applet.folder
    guard applet.runner != nil else { return }

    do {
      let versions = try await queued(applet) { try await AppletVersions(folder: folder).list(limit: AppletVersions.menuLimit) }
      let entries = AppletVersions.menuEntries(versions)

      applet.listedVersions = Set(entries.map(\.id))
      applet.runner?.setVersions(entries.map { ShellMenuItem(id: $0.id, title: $0.title, subtitle: $0.subtitle) })
    } catch {
      log.error("Versions of \(folder.path, privacy: .public) not listed: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// Runs `work` after everything queued before it for the applet.
  @discardableResult
  private func queued<Result: Sendable>(_ applet: DockApplet, _ work: @escaping @Sendable () async throws -> Result) async throws -> Result {
    let previous = applet.versionWork
    let task = Task {
      await previous?.value
      return try await work()
    }

    applet.versionWork = Task { _ = await task.result }
    return try await task.value
  }
}

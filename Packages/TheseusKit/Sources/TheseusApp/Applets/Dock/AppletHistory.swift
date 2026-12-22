import AppKit
import TheseusCore

/// Each applet's versions: saved when a turn starts on a changed folder and when it ends, when the applet quits with changes and before a
/// restore. The applet's File > Revert To lists the newest and restores one, and Edit Prompt restores the version from before the edited
/// turn. Git runs one command at a time for each applet.
@MainActor
final class AppletHistory {
  private unowned let services: AppServices
  /// The last piece of work queued for each applet, by folder path, which the next waits for.
  private var queues: [String: Task<Void, Never>] = [:]
  /// The version ids each applet's File > Revert To lists now, by folder path. A choice from the menu has to be one of them.
  private var listed: [String: Set<String>] = [:]

  init(services: AppServices) { self.services = services }

  /// Saves the applet's folder as a version when it changed, then lists the versions in the applet's menu again.
  func commit(_ folder: URL, _ message: String, prompt: String? = nil) {
    Task {
      do {
        try await queued(folder) { try await AppletVersions(folder: folder).commit(message, prompt: prompt) }
      } catch {
        log.error("Version of \(folder.path, privacy: .public) not saved: \(error.localizedDescription, privacy: .public)")
      }

      await sendVersions(folder)
    }
  }

  /// Theseus is quitting: saves each applet in `folders` that changed since its last version.
  func commitAll(_ folders: [URL]) async {
    for folder in folders {
      do {
        try await queued(folder) { try await AppletVersions(folder: folder).commit(AppletVersions.editsMessage) }
      } catch {
        log.error("Version of \(folder.path, privacy: .public) not saved at quit: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  /// File > Revert To: restores a version the menu lists, which saves the state before it first.
  func revert(_ folder: URL, to id: String) {
    guard listed[folder.standardizedFileURL.path]?.contains(id) == true else { return log.error("Revert to \(id, privacy: .public) is not a listed version") }

    Task {
      do {
        try await restore(folder, to: id)
      } catch {
        services.appletPanels.show(folder)
        services.appletPanels.panel(for: folder).presentError(error)
      }
    }
  }

  /// Edit Prompt: puts the folder back as it was before the turn of the first of `prompts`, message uuids in turn order, that saved a
  /// version. Does nothing when none did.
  func restore(_ folder: URL, before prompts: [String]) async throws {
    let versions = AppletVersions(folder: folder)
    guard let version = try await queued(folder, { try await versions.version(before: Set(prompts)) }) else { return }

    try await restore(folder, to: version.id)
  }

  private func restore(_ folder: URL, to id: String) async throws {
    let runtime = services.applets
    let wasVouched = runtime.trust.isVouched(folder)

    try await queued(folder) { try await AppletVersions(folder: folder).restore(id) }

    // The person chose the version, so an applet they vouched for keeps the vouch with the sources it brings back.
    if wasVouched { try runtime.trust.vouchForApplet(folder) }

    // A restore during a turn rebuilds too, since the person asked for it.
    if runtime.isAppletConnected(folder), let loaded = runtime.loadedApplet(at: ArtifactRegistry.key(for: folder)) {
      do {
        try await runtime.withSettled(loaded, evenIfHeld: true) { _ in }
      } catch {
        log.error("Applet \(folder.path, privacy: .public) not rebuilt after a restore: \(error.localizedDescription, privacy: .public)")
      }
    }

    await runtime.resendData(folder)
    await sendVersions(folder)
  }

  /// Lists the newest versions in the applet's File > Revert To.
  func sendVersions(_ folder: URL) async {
    let path = folder.standardizedFileURL.path

    do {
      let versions = try await queued(folder) { try await AppletVersions(folder: folder).list(limit: AppletVersions.menuLimit) }
      let entries = AppletVersions.menuEntries(versions)

      listed[path] = Set(entries.map(\.id))
      services.applets.appletProcess(of: folder)?.runner.setVersions(entries.map { ShellMenuItem(id: $0.id, title: $0.title, subtitle: $0.subtitle) })
    } catch {
      log.error("Versions of \(path, privacy: .public) not listed: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// Runs `work` after everything queued before it for the applet.
  @discardableResult
  private func queued<Result: Sendable>(_ folder: URL, _ work: @escaping @Sendable () async throws -> Result) async throws -> Result {
    let path = folder.standardizedFileURL.path
    let previous = queues[path]
    let task = Task {
      await previous?.value
      return try await work()
    }

    queues[path] = Task { _ = await task.result }
    return try await task.value
  }
}

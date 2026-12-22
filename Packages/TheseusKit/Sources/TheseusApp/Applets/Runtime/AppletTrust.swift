import AppKit
import TheseusCore
import TheseusUI

/// What the user decided about each applet: whether it may run and with what grants, whether Claude may read and drive it,
/// and the registry that records it. Every registry edit goes through the runtime, which then starts or stops each applet whose
/// approval the edit changed.
@MainActor
public final class AppletTrust {
  struct ManifestChanged: Error {}

  private unowned let runtime: AppletRuntime
  private let localArtifacts: LocalArtifacts
  private let decisions = AppletDecisions(library: LocalArtifacts.library)

  init(runtime: AppletRuntime, localArtifacts: LocalArtifacts) {
    self.runtime = runtime
    self.localArtifacts = localArtifacts

    if let notice = decisions.notice { log.error("\(notice, privacy: .public)") }
  }

  // MARK: Queries

  /// The approval's state, for what shows it: the tab's status, Settings, menus and the messages that name why an applet is stopped.
  func approval(of folder: URL) -> AppletApproval { decisions.approval(of: folder) }

  /// Whether the applet may build, load, run and be answered now. Every gate on running an applet asks this.
  func mayServe(_ folder: URL) -> Bool { decisions.mayServe(folder) }

  /// Whether the user lets Claude read and drive the applet, with its sources as they were when the user vouched for them.
  func isVouched(_ folder: URL) -> Bool { decisions.readable?.isVouched(folder) ?? false }

  /// Whether a source changed outside Claude since the user vouched for the applet.
  func vouchIsStale(_ folder: URL) -> Bool { decisions.readable?.vouchIsStale(folder) ?? false }

  /// The folder an `artifact://` address names with the registry as saved now, for `WebArtifactAccess.mayServe()` to check off the
  /// main actor. Nil while the registry does not read or a decision is not saved, so no page is served on a guess.
  func webArtifactAccess(id: String) -> WebArtifactAccess? {
    guard decisions.failure == nil, let registry = decisions.readable, let folder = localArtifacts.folder(id: id) else { return nil }
    return WebArtifactAccess(folder: folder, registry: registry)
  }

  /// What the running applet was granted: what its approved manifest declares.
  func grants(of folder: URL) -> AppletGrants {
    do {
      let check = try ManifestCheck(folder: folder)
      guard decisions.mayServe(folder, check: check), let registry = decisions.readable else { return AppletGrants(declared: [:]) }

      return registry.appletGrants(of: folder, manifest: check.manifest) ?? check.grants
    } catch CocoaError.fileReadNoSuchFile {
      return AppletGrants(declared: [:])
    } catch {
      log.error("Grants of \(folder.path, privacy: .private) not read: \(error.localizedDescription, privacy: .public)")
      return AppletGrants(declared: [:])
    }
  }

  var registryNotice: String? {
    _ = runtime.revision
    return decisions.notice
  }

  func requireActive(_ loaded: LoadedApplet) throws {
    let name = isVouched(loaded.folder) ? loaded.name : "Applet \(loaded.id)"

    switch approval(of: loaded.folder) {
    case .on:
      return
    case .off:
      throw ToolFailure("\(name) is turned off.")
    case .crashed:
      throw ToolFailure("\(name) is off because it crashed.")
    case .unapproved:
      throw ToolFailure("\(name) waits for the user to click Open on its approval page.")
    }
  }

  /// The sources the user vouched for, while they still match the folder; nil otherwise.
  func vouchedSources(of folder: URL) -> [String: String]? {
    isVouched(folder) ? decisions.readable?.artifacts[ArtifactRegistry.key(for: folder)]?.vouch : nil
  }

  /// The sidebar lists the last loaded build of the applet at `path` declared, nil while it has no record.
  func lists(at path: String) -> [TheseusCore.Mount]? { decisions.readable?.artifacts[path]?.lists }

  /// The recorded applets a project window shows whose folders are still there, sorted by path.
  func recorded(in project: URL) -> [URL] {
    (decisions.readable?.artifacts.keys.sorted() ?? []).map { URL(filePath: $0, directoryHint: .isDirectory) }.filter { folder in
      AppletRuntime.isInScope(folder, project: project) && LocalArtifact.isApplet(folder)
    }
  }

  /// What the folder's last approved manifest declared, nil before any approval.
  func approved(_ folder: URL) -> ArtifactRegistry.Approved? { decisions.readable?.artifacts[ArtifactRegistry.key(for: folder)]?.approved }

  /// A line per capability of `grants` for the approval page, each one the folder's last approval did not cover marked as new.
  func approvalLines(for folder: URL, grants: AppletGrants) -> [String] { grants.approvalLines(marking: approved(folder)?.added(in: grants) ?? []) }

  /// Each recorded list title is quoted and cut to 40 characters, so none reads as a sentence of the page.
  func sidebarApprovalLine(for folder: URL) -> String {
    let known = lists(at: ArtifactRegistry.key(for: folder))?.map(\.title) ?? []
    let titles = known.map { String(localized: .appletApprovalSidebarTitle(title: String($0.prefix(40)))) }
    guard !titles.isEmpty else { return String(localized: .appletApprovalSidebarMayAdd) }

    return String(localized: .appletApprovalSidebarKnown(titles: titles.formatted(.list(type: .and))))
  }

  /// What the applet's manifest declares beyond its grants, as approval page lines; empty when nothing waits.
  func pendingGrantLines(of folder: URL) -> [String] {
    do {
      let pending = decisions.readable?.pendingGrants(of: folder, manifest: try ManifestCheck(folder: folder).manifest) ?? [:]
      guard !pending.isEmpty else { return [] }

      let grants = AppletGrants(declared: pending)

      return (grants.capabilities.isEmpty ? [] : grants.approvalLines(marking: [])) + (grants.unknown.isEmpty ? [] : [String(localized: .appletApprovalNewer)])
    } catch {
      log.error("Manifest of \(folder.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      return []
    }
  }

  // MARK: Decisions

  /// Turns an applet on or off. Turning on also clears a crash. An applet turned off gives up its runner, and its tabs and lists
  /// say it is off. A registry that can't be saved puts up an error on `window`; nil only logs it, for a caller that shows the
  /// registry's notice itself.
  func setEnabled(_ enabled: Bool, _ folder: URL, window: NSWindow?) {
    let path = ArtifactRegistry.key(for: folder)
    let saved = editRegistry(stopping: enabled ? nil : (path, false)) { registry in
      if enabled {
        registry.artifacts[path]?.enabled = true
        registry.artifacts[path]?.crashed = false
      }
    }

    if !saved, let notice = registryNotice {
      showError(ToolFailure(notice), as: "Applet Decision Could Not Be Saved", on: window)
    }

    if enabled {
      if saved { runtime.start(folder) }

      return
    }

    runtime.stop(path)
  }

  /// Records the user's approval of the manifest of `expectedHash`, so the applet runs with what it declares until the manifest
  /// changes, and with `vouch` the user's vouch for its sources as they are now. A capability this Theseus does not know refuses it.
  func approve(_ folder: URL, expectedHash: String, vouch: Bool) throws {
    let folder = LocalArtifact.canonicalFolder(folder)
    let check = try ManifestCheck(folder: folder)
    guard expectedHash == check.hash else { throw ManifestChanged() }

    guard check.grants.unknown.isEmpty else {
      throw ToolFailure("\(runtime.name(of: folder)) declares \(check.grants.unknown.joined(separator: ", ")), which this Theseus does not know.")
    }

    let sources = vouch ? try LocalArtifact.sourceHashes(in: folder) : nil

    // A build already in a runner keeps it; the grants go ahead of the scenes that starting shows.
    runtime.runner(of: folder)?.setCapabilities(folder: folder, capabilities: check.grants.capabilities)

    let saved = editRegistry { $0.recordApproval(of: folder, manifestHash: check.hash, grants: check.grants, vouch: sources) }

    guard saved else { throw ToolFailure(registryNotice ?? String(localized: .appletApprovalNotSaved)) }

    if let slot = runtime.pool.runner(of: folder)?.slot { runtime.context.resendWindows(slot: slot) }

    runtime.start(folder)
  }

  /// The user vouches again for an applet whose sources changed outside Claude, as they are now.
  func vouch(for folder: URL, window: NSWindow?) {
    guard mayServe(folder), vouchIsStale(folder) else { return }

    let key = ArtifactRegistry.key(for: folder)

    do {
      let sources = try LocalArtifact.sourceHashes(in: folder)
      guard editRegistry({ $0.artifacts[key]?.vouch = sources }) else { throw ToolFailure(registryNotice ?? String(localized: .appletApprovalNotSaved)) }
    } catch {
      showError(error, as: String(localized: .appletVouchFailed), on: window)
    }

    runtime.loadedApplet(at: key)?.announce()
  }

  /// Records the user's vouch for an applet: `sources` carried from the applet Add to Dock moved, or for an applet the user just made with
  /// New Theseus Applet, its sources as they are now.
  func vouchForApplet(_ folder: URL, sources: [String: String]? = nil) throws {
    let key = ArtifactRegistry.key(for: folder)
    let vouch = try sources ?? LocalArtifact.sourceHashes(in: folder)
    guard editRegistry({ $0.artifacts[key, default: .init()].vouch = vouch }) else { throw ToolFailure(registryNotice ?? String(localized: .appletApprovalNotSaved)) }
  }

  /// An applet Theseus made runs from the start with no grants, unless it has grants already. It keeps running through every later change
  /// to its manifest, and what a change asks for waits for the person's click (`grantApplet`). Running it vouches for nothing: Claude reads
  /// and drives only an applet the user made in Theseus or kept from an applet they vouched for (`vouchForApplet`). It takes the applet's
  /// connected process, which only the process's hello produces, so no caller can name a folder to run without approval.
  func trustApplet(_ runner: ProcessRunner) throws {
    let path = ArtifactRegistry.key(for: runner.folder)
    guard decisions.readable?.artifacts[path]?.granted == nil else { return }

    let saved = editRegistry { registry in
      if registry.artifacts[path]?.granted == nil { registry.artifacts[path, default: .init()].granted = [:] }
    }
    guard saved else { throw ToolFailure(registryNotice ?? String(localized: .appletApprovalNotSaved)) }
  }

  /// The person's click on the panel's card: the applet is granted every capability its manifest declares now that this Theseus knows.
  func grantApplet(_ folder: URL) throws {
    let path = ArtifactRegistry.key(for: folder)
    let known = (try ManifestCheck(folder: folder).manifest.capabilities ?? [:]).filter { TheseusCore.AppletCapability(rawValue: $0.key) != nil }
    let saved = editRegistry { $0.artifacts[path, default: .init()].granted = known }
    guard saved else { throw ToolFailure(registryNotice ?? String(localized: .appletApprovalNotSaved)) }

    runtime.runner(of: folder)?.setCapabilities(folder: folder, capabilities: grants(of: folder).capabilities)
  }

  /// A Theseus session's Write, Edit, MultiEdit or NotebookEdit saved `file`, so a source of an applet the user vouched for keeps
  /// its vouch. Changes made any other way are outside edits.
  public func sessionWrote(_ file: URL) {
    let path = LocalArtifact.canonicalFolder(file).path
    guard decisions.readable?.artifacts.contains(where: { $0.value.vouch != nil && path.hasPrefix($0.key + "/") }) == true else { return }

    var changed: [String] = []
    editRegistry { changed = $0.vouchForWrite(of: file) }

    for key in changed { runtime.loadedApplet(at: key)?.announce() }
  }

  /// Every applet that loads gets a record, which lists it in the Projects window's Artifacts and keeps its sidebar lists across launches. The lists are
  /// those of the build its runner loaded last.
  func recordLists(of loaded: LoadedApplet) {
    guard let contents = loaded.contents else { return }

    let path = loaded.folder.path
    let lists = contents.lists
    guard let registry = decisions.readable, registry.artifacts[path]?.lists != lists else { return }

    editRegistry { $0.artifacts[path, default: .init()].lists = lists }
  }

  /// Counts one `ask` call of the running applet against its `ArtifactRegistry.dailyAsks` for today, saved so a relaunch does not
  /// reset it. A refused call edits nothing; throws when the registry does not read or save.
  func spendAsk(by loaded: LoadedApplet) throws -> ArtifactRegistry.AskOutcome {
    let now = Date.now
    var outcome = try decisions.askOutcome(by: loaded.folder, on: now)
    guard outcome == .counted else { return outcome }

    guard editRegistry({ outcome = $0.spendAsk(by: loaded.folder, on: now) }) else { throw ToolFailure(registryNotice ?? String(localized: .appletApprovalNotSaved)) }

    return outcome
  }

  /// Turns off the applet at `path` as crashed, which holds for this launch even when the registry can't be saved.
  func recordCrash(at path: String) { editRegistry(stopping: (path, true)) { _ in } }

  /// Turns off a library entry moved to the Trash and forgets its record.
  func forgetEntry(at path: String) { editRegistry(stopping: (path, false)) { $0.artifacts[path] = nil } }

  /// Saves an edit of the registry, with `stop` turning one applet off even when the save fails.
  @discardableResult
  private func editRegistry(stopping stop: (path: String, crashed: Bool)? = nil, _ edit: (inout ArtifactRegistry) -> Void) -> Bool {
    runtime.followApprovals {
      let saved = decisions.edit(stopping: stop, edit)

      if let notice = decisions.notice { log.error("\(notice, privacy: .public)") }

      return saved
    }
  }
}

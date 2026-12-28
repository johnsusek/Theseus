import AppKit
import TheseusCore
import TheseusStorage
import TheseusUI

/// What the user decided about each applet: whether it may run and with what grants, whether Claude may read and drive it,
/// and the registry that records it. Every registry edit goes through the runtime, which then starts or stops each applet whose
/// approval the edit changed.
@MainActor
public final class AppletTrust {
  struct ManifestChanged: Error {}

  private unowned let runtime: AppletRuntime
  private let library: Library
  private let decisions = AppletDecisions(directory: AppPaths.support)
  private var writes = ClaudeWrites()
  private var liveFolders: Set<String> = []

  func isLive(_ folder: URL) -> Bool { liveFolders.contains(folder.path) }

  func setLive(_ live: Bool, for folder: URL) {
    if live, mayServe(folder) {
      liveFolders.insert(folder.path)
    } else {
      liveFolders.remove(folder.path)
    }
  }

  init(runtime: AppletRuntime, library: Library) {
    self.runtime = runtime
    self.library = library

    if let notice = decisions.notice { log.error("\(notice, privacy: .public)") }
  }

  // MARK: Queries

  /// The approval's state, for what shows it: the tab's status, Settings, menus and the messages that name why an applet is stopped.
  func approval(of folder: URL) -> AppletApproval { runtime.isInProject(folder) ? decisions.approval(of: folder) : .unapproved }

  /// Whether the applet may build, load, run and be answered now. Every gate on running an applet asks this.
  func mayServe(_ folder: URL) -> Bool { runtime.isInProject(folder) && decisions.mayServe(folder) }

  func runHashes(_ folder: URL) -> [String: String]? { decisions.readable?.entries[LibraryRegistry.key(for: folder)]?.runHashes }

  func permits(_ hashes: [String: String], in folder: URL) -> Bool {
    runHashes(folder) == hashes && mayServe(folder)
  }

  /// Whether the user lets Claude read and drive the applet, with its sources as they were when the user vouched for them.
  func vouchedHashes(_ folder: URL) -> [String: String]? { decisions.readable?.entries[LibraryRegistry.key(for: folder)]?.vouch }

  func isVouched(_ folder: URL) -> Bool { decisions.readable?.isVouched(folder) ?? false }

  /// Whether a source changed outside Claude since the user vouched for the applet.
  func vouchIsStale(_ folder: URL) -> Bool { decisions.readable?.vouchIsStale(folder) ?? false }

  /// The folder an `artifact://` address names with the registry as saved now, for `WebArtifactAccess.mayServe()` to check off the
  /// main actor. Nil while the registry does not read or a decision is not saved, so no page is served on a guess.
  func webArtifactAccess(id: String) -> WebArtifactAccess? {
    guard decisions.failure == nil, let registry = decisions.readable, let folder = library.folder(id: id) else { return nil }
    return WebArtifactAccess(folder: folder, registry: registry)
  }

  /// What the running applet was granted: what its approved manifest declares.
  func grants(of folder: URL) -> AppletGrants {
    do {
      let check = try ManifestCheck(folder: folder)
      guard runtime.isInProject(folder), decisions.mayServe(folder, check: check) else { return AppletGrants(declared: [:]) }

      return check.grants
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

  /// The recorded applets a project window shows whose folders are still there, sorted by path.
  func recorded(in project: URL) -> [URL] {
    (decisions.readable?.entries.keys.sorted() ?? []).map { URL(filePath: $0, directoryHint: .isDirectory) }.filter { folder in
      AppletRuntime.isInScope(folder, project: project) && Library.Item.isApplet(folder)
    }
  }

  /// What the folder's last approved manifest declared, nil before any approval.
  func approved(_ folder: URL) -> LibraryRegistry.Approved? { decisions.readable?.entries[LibraryRegistry.key(for: folder)]?.approved }

  /// A line per capability of `grants` for the approval page, each one the folder's last approval did not cover marked as new.
  func approvalLines(for folder: URL, grants: AppletGrants) -> [String] { grants.approvalLines(marking: approved(folder)?.added(in: grants) ?? []) }

  // MARK: Decisions

  /// Turns an applet on or off. Turning on also clears a crash. An applet turned off gives up its runner, and its tabs
  /// say it is off. A registry that can't be saved puts up an error on `window`; nil only logs it, for a caller that shows the
  /// registry's notice itself.
  func setEnabled(_ enabled: Bool, _ folder: URL, window: NSWindow?) {
    let path = LibraryRegistry.key(for: folder)
    let saved = editRegistry(stopping: enabled ? nil : path) { registry in
      guard enabled else { return }

      registry.entries[path]?.enabled = true
      decisions.clearCrash(at: path)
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

  func approve(_ folder: URL, expected: [String: String], vouch: Bool) throws {
    let folder = Library.Item.canonicalFolder(folder)
    guard runtime.isInProject(folder) else { throw ToolFailure(Library.Item.appletLocation) }

    let snapshot = try AppletSnapshot(in: folder)
    let check = snapshot.check
    guard snapshot.hashes == expected else { throw ManifestChanged() }

    guard check.grants.unknown.isEmpty else {
      throw ToolFailure("\(runtime.name(of: folder)) declares \(check.grants.unknown.joined(separator: ", ")), which this Theseus does not know.")
    }

    setLive(false, for: folder)
    runtime.stop(folder.path)

    let saved = editRegistry {
      $0.recordApproval(of: folder, manifestHash: check.hash, grants: check.grants, runHashes: snapshot.hashes, vouch: vouch ? snapshot.hashes : nil)
    }

    runtime.start(folder)
    guard saved else { throw ToolFailure(registryNotice ?? String(localized: .appletApprovalNotSaved)) }
  }

  /// Approves an applet that waits for approval and that Claude wrote in full, and lets Claude read and drive it, with no question to
  /// the user. Any other applet, and one the user opened without letting Claude in, keeps waiting on its approval page.
  func approveClaudeWork(_ folder: URL) {
    guard runtime.isInProject(folder), Library.Item.isApplet(folder), approval(of: folder) == .unapproved, let registry = decisions.readable, registry.entries[LibraryRegistry.key(for: folder)]?.manifestHash == nil else { return }

    do {
      let sources = try Library.Item.sourceHashes(in: folder)
      guard writes.cover(sources, in: folder), sources.keys.contains(where: { $0.hasSuffix(".swift") }),
            try ManifestCheck(folder: folder).grants.capabilities.isEmpty else { return }

      try approve(folder, expected: sources, vouch: true)
    } catch {
      log.error("Claude's applet \(folder.path, privacy: .private) not approved: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// The user vouches again for an applet whose sources changed outside Claude, as they are now.
  func vouch(for folder: URL, window: NSWindow?) {
    guard mayServe(folder), vouchIsStale(folder) else { return }

    let key = LibraryRegistry.key(for: folder)

    do {
      let sources = try Library.Item.sourceHashes(in: folder)
      guard sources == runHashes(folder) else { throw ManifestChanged() }

      runtime.stop(folder.path)
      let saved = editRegistry { $0.entries[key]?.vouch = sources }
      runtime.start(folder)
      guard saved else { throw ToolFailure(registryNotice ?? String(localized: .appletApprovalNotSaved)) }
    } catch {
      showError(error, as: String(localized: .appletVouchFailed), on: window)
    }

    runtime.loadedApplet(at: key)?.announce()
  }

  func createdManifest(for folder: URL) {
    do {
      let data = try Library.Item.manifestData(in: folder)
      let check = try ManifestCheck(data: data)
      guard check.manifest == Library.Item.Manifest(name: Library.Item.manifestName(folder.lastPathComponent)) else { return }

      writes.note(folder.appending(path: Library.Item.appletManifest), original: nil, result: data)
    } catch {
      log.error("Created manifest could not be verified: \(error.localizedDescription, privacy: .public)")
    }
  }

  public func sessionWrote(_ file: URL, original: Data?, result: Data) {
    guard file.pathExtension == "swift" || file.lastPathComponent == Library.Item.appletManifest else { return }

    let file = Library.Item.canonicalFolder(file)
    writes.note(file, original: original, result: result)
    var folder = file.deletingLastPathComponent()

    while folder.path != "/", folder.pathComponents.count > 2 {
      if folder.deletingLastPathComponent().lastPathComponent == "applets", runtime.isInProject(folder), Library.Item.isApplet(folder) {
        if isLive(folder) {
          verify(file, original: original, result: result, in: folder)
        } else if runtime.loadedApplet(at: folder.path) != nil {
          approveClaudeWork(folder)
        }

        return
      }

      folder.deleteLastPathComponent()
    }
  }

  private func verify(_ file: URL, original: Data?, result: Data, in folder: URL) {
    let key = folder.path
    var accepted = false
    let saved = editRegistry { registry in
      do {
        accepted = try registry.verifyEdit(in: folder, file: file, original: original, result: result)
      } catch {
        log.error("Could not verify \(file.path, privacy: .private): \(error.localizedDescription, privacy: .public)")
      }
    }

    guard saved, accepted else {
      liveFolders.remove(key)
      runtime.loadedApplet(at: key)?.announce()
      return
    }

    runtime.start(folder)
    if let loaded = runtime.loadedApplet(at: key) { Task { await loaded.build.current() } }
  }

  /// Every applet that loads gets a record, which lists it in the Projects window's Artifacts.
  func record(_ loaded: LoadedApplet) {
    let path = loaded.folder.path
    guard let registry = decisions.readable, registry.entries[path] == nil else { return }

    editRegistry { $0.entries[path] = $0.entries[path] ?? .init() }
  }

  /// Counts one `ask` call of the running applet against its `LibraryRegistry.dailyAsks` for today, saved so a relaunch does not
  /// reset it. A refused call edits nothing; throws when the registry does not read or save.
  func spendAsk(by loaded: LoadedApplet) throws -> LibraryRegistry.AskOutcome {
    let now = Date.now
    var outcome = try decisions.askOutcome(by: loaded.folder, on: now)
    guard outcome == .counted else { return outcome }

    guard editRegistry({ outcome = $0.spendAsk(by: loaded.folder, on: now) }) else { throw ToolFailure(registryNotice ?? String(localized: .appletApprovalNotSaved)) }

    return outcome
  }

  /// Turns off the applet at `path` as crashed until the user restarts it or Theseus relaunches.
  func recordCrash(at path: String) {
    _ = runtime.followApprovals {
      decisions.recordCrash(at: path)
      return true
    }
  }

  /// Turns off a library entry moved to the Trash and forgets its record.
  func forgetEntry(at path: String) { editRegistry(stopping: path) { $0.entries[path] = nil } }

  /// Saves an edit of the registry, with `stop` turning one applet off even when the save fails.
  @discardableResult
  private func editRegistry(stopping stop: String? = nil, _ edit: (inout LibraryRegistry) -> Void) -> Bool {
    runtime.followApprovals {
      let saved = decisions.edit(stopping: stop, edit)

      if let notice = decisions.notice { log.error("\(notice, privacy: .public)") }

      return saved
    }
  }
}

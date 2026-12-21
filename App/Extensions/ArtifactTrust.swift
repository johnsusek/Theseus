import AppKit
import TheseusCore
@_spi(Host) import TheseusExtensionKit

/// What the user decided about each native artifact: whether it may run and with what grants, whether Claude may read and drive it,
/// and the registry that records it. Every registry edit goes through the runtime, which then starts or stops each artifact whose
/// approval the edit changed.
@MainActor
final class ArtifactTrust {
  struct ManifestChanged: Error {}

  private unowned let runtime: ExtensionLoader
  private let localArtifacts: LocalArtifacts
  private let decisions = ExtensionDecisions(store: ExtensionStore(folder: LocalArtifacts.library))

  init(runtime: ExtensionLoader, localArtifacts: LocalArtifacts) {
    self.runtime = runtime
    self.localArtifacts = localArtifacts

    if let notice = decisions.notice { log.error("\(notice, privacy: .public)") }
  }

  // MARK: Queries

  func approval(of folder: URL) -> ExtensionApproval { decisions.approval(of: folder) }

  /// Whether the user lets Claude read and drive the artifact, with its sources as they were when the user vouched for them.
  func isVouched(_ folder: URL) -> Bool { decisions.registry.isVouched(folder) }

  /// Whether a source changed outside Claude since the user vouched for the artifact.
  func vouchIsStale(_ folder: URL) -> Bool { decisions.registry.vouchIsStale(folder) }

  func webArtifactAccess(id: String) -> WebArtifactAccess? {
    guard decisions.failure == nil, let folder = localArtifacts.folder(id: id) else { return nil }
    return WebArtifactAccess(folder: folder, registry: decisions.registry)
  }

  /// What the running artifact was granted: what its approved manifest declares.
  func grants(of folder: URL) -> AppGrants {
    do {
      let check = try ManifestCheck(folder: folder)
      guard decisions.approval(of: folder, check: check) == .on else { return AppGrants(declared: [:]) }

      return decisions.registry.appGrants(of: folder, manifest: check.manifest) ?? check.grants
    } catch CocoaError.fileReadNoSuchFile {
      return AppGrants(declared: [:])
    } catch {
      log.error("Grants of \(folder.path, privacy: .private) not read: \(error.localizedDescription, privacy: .public)")
      return AppGrants(declared: [:])
    }
  }

  var registryNotice: String? {
    _ = runtime.revision
    return decisions.notice
  }

  func requireActive(_ loaded: LoadedExtension) throws {
    let name = isVouched(loaded.folder) ? loaded.name : "App \(loaded.id)"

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
    isVouched(folder) ? decisions.registry.artifacts[ExtensionRegistry.key(for: folder)]?.vouch : nil
  }

  /// The sidebar lists the last loaded build of the artifact at `path` declared, nil while it has no record.
  func lists(at path: String) -> [TheseusCore.Mount]? { decisions.registry.artifacts[path]?.lists }

  /// The recorded artifacts a project window shows whose folders are still there, sorted by path.
  func recorded(in project: URL) -> [URL] {
    decisions.registry.artifacts.keys.sorted().map { URL(filePath: $0, directoryHint: .isDirectory) }.filter { folder in
      ExtensionLoader.isInScope(folder, project: project) && FileManager.default.fileExists(atPath: LocalArtifact.manifestFile(in: folder).path)
    }
  }

  /// What the folder's last approved manifest declared, nil before any approval.
  func approved(_ folder: URL) -> ExtensionRegistry.Approved? { decisions.registry.artifacts[ExtensionRegistry.key(for: folder)]?.approved }

  /// A line per capability of `grants` for the approval page, each one the folder's last approval did not cover marked as new.
  func approvalLines(for folder: URL, grants: AppGrants) -> [String] { grants.approvalLines(marking: approved(folder)?.added(in: grants) ?? []) }

  /// Each recorded list title is quoted and cut to 40 characters, so none reads as a sentence of the page.
  func sidebarApprovalLine(for folder: URL) -> String {
    let known = lists(at: ExtensionRegistry.key(for: folder))?.map(\.title) ?? []
    let titles = known.map { String(localized: .artifactApprovalSidebarTitle(title: String($0.prefix(40)))) }
    guard !titles.isEmpty else { return String(localized: .artifactApprovalSidebarMayAdd) }

    return String(localized: .artifactApprovalSidebarKnown(titles: titles.formatted(.list(type: .and))))
  }

  /// What the app's manifest declares beyond its grants, as approval page lines; empty when nothing waits.
  func pendingGrantLines(of folder: URL) -> [String] {
    do {
      let pending = decisions.registry.pendingGrants(of: folder, manifest: try ManifestCheck(folder: folder).manifest)
      guard !pending.isEmpty else { return [] }

      let grants = AppGrants(declared: pending)

      return (grants.capabilities.isEmpty ? [] : grants.approvalLines(marking: [])) + (grants.unknown.isEmpty ? [] : [String(localized: .artifactApprovalNewer)])
    } catch {
      log.error("Manifest of \(folder.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      return []
    }
  }

  // MARK: Decisions

  /// Turns an artifact on or off. Turning on also clears a crash. An artifact turned off gives up its runner, and its tabs and lists
  /// say it is off. A registry that can't be saved puts up an error on `window`; nil only logs it, for a caller that shows the
  /// registry's notice itself.
  func setEnabled(_ enabled: Bool, _ folder: URL, window: NSWindow?) {
    let path = ExtensionRegistry.key(for: folder)
    let saved = editRegistry(stopping: enabled ? nil : (path, false)) { registry in
      if enabled {
        registry.artifacts[path]?.enabled = true
        registry.artifacts[path]?.crashed = false
      }
    }

    if !saved, let notice = registryNotice {
      showError(ToolFailure(notice), as: "Artifact Decision Could Not Be Saved", on: window)
    }

    if enabled {
      if saved { runtime.start(folder) }

      return
    }

    runtime.stop(path)
  }

  /// Records the user's approval of the manifest of `expectedHash`, so the artifact runs with what it declares until the manifest
  /// changes, and with `vouch` the user's vouch for its sources as they are now. A capability this Theseus does not know refuses it,
  /// and an app from a link is never vouched for.
  func approve(_ folder: URL, expectedHash: String, vouch: Bool) throws {
    let folder = LocalArtifact.canonicalFolder(folder)
    let check = try ManifestCheck(folder: folder)
    guard expectedHash == check.hash else { throw ManifestChanged() }

    let source = try check.source()

    switch check.refusal(source: source) {
    case .linkedConversations: throw ToolFailure(String(localized: .artifactApprovalLinkedConversations))
    case .unknown(let names): throw ToolFailure("\(runtime.name(of: folder)) declares \(names.joined(separator: ", ")), which this Theseus does not know.")
    case nil: break
    }

    let sources = vouch && source == nil ? try LocalArtifact.sourceHashes(in: folder) : nil

    // A build already in a runner keeps it; the grants go ahead of the scenes that starting shows.
    runtime.runner(of: folder)?.setCapabilities(folder: folder, capabilities: check.grants.capabilities)

    let saved = editRegistry { $0.recordApproval(of: folder, manifestHash: check.hash, grants: check.grants, vouch: sources) }

    guard saved else { throw ToolFailure(registryNotice ?? String(localized: .artifactApprovalNotSaved)) }

    if let slot = runtime.pool.runner(of: folder)?.slot { runtime.context.resendWindows(slot: slot) }

    runtime.start(folder)
  }

  /// The user vouches again for an artifact whose sources changed outside Claude, as they are now.
  func vouch(for folder: URL, window: NSWindow?) {
    guard approval(of: folder) == .on, vouchIsStale(folder) else { return }

    let key = ExtensionRegistry.key(for: folder)

    do {
      let sources = try LocalArtifact.sourceHashes(in: folder)
      guard editRegistry({ $0.artifacts[key]?.vouch = sources }) else { throw ToolFailure(registryNotice ?? String(localized: .artifactApprovalNotSaved)) }
    } catch {
      showError(error, as: String(localized: .artifactVouchFailed), on: window)
    }

    runtime.loadedExtension(at: key)?.announce()
  }

  /// Records the user's vouch for an app: `sources` carried from the artifact Keep as App moved, or for an app the user just made with
  /// New Theseus App, its sources as they are now.
  func vouchForApp(_ folder: URL, sources: [String: String]? = nil) throws {
    let key = ExtensionRegistry.key(for: folder)
    let vouch = try sources ?? LocalArtifact.sourceHashes(in: folder)
    guard editRegistry({ $0.artifacts[key, default: .init()].vouch = vouch }) else { throw ToolFailure(registryNotice ?? String(localized: .artifactApprovalNotSaved)) }
  }

  /// An app Theseus made runs from the start with no grants, unless it has grants already. It keeps running through every later change
  /// to its manifest, and what a change asks for waits for the person's click (`grantApp`). Running it vouches for nothing: Claude reads
  /// and drives only an app the user made in Theseus or kept from an artifact they vouched for (`vouchForApp`). It takes the app's
  /// connected process, which only the process's hello produces, so no caller can name a folder to run without approval.
  func trustApp(_ runner: ProcessRunner) throws {
    let path = ExtensionRegistry.key(for: runner.folder)
    guard decisions.registry.artifacts[path]?.granted == nil else { return }

    let saved = editRegistry { registry in
      if registry.artifacts[path]?.granted == nil { registry.artifacts[path, default: .init()].granted = [:] }
    }
    guard saved else { throw ToolFailure(registryNotice ?? String(localized: .artifactApprovalNotSaved)) }
  }

  /// The person's click on the panel's card: the app is granted every capability its manifest declares now that this Theseus knows.
  func grantApp(_ folder: URL) throws {
    let path = ExtensionRegistry.key(for: folder)
    let known = (try ManifestCheck(folder: folder).manifest.capabilities ?? [:]).filter { TheseusCore.ArtifactCapability(rawValue: $0.key) != nil }
    let saved = editRegistry { $0.artifacts[path, default: .init()].granted = known }
    guard saved else { throw ToolFailure(registryNotice ?? String(localized: .artifactApprovalNotSaved)) }

    runtime.runner(of: folder)?.setCapabilities(folder: folder, capabilities: grants(of: folder).capabilities)
  }

  /// A Theseus session's Write, Edit, MultiEdit or NotebookEdit saved `file`, so a source of an artifact the user vouched for keeps
  /// its vouch. Changes made any other way are outside edits.
  func sessionWrote(_ file: URL) {
    let path = LocalArtifact.canonicalFolder(file).path
    guard decisions.registry.artifacts.contains(where: { $0.value.vouch != nil && path.hasPrefix($0.key + "/") }) else { return }

    var changed: [String] = []
    editRegistry { changed = $0.vouchForWrite(of: file) }

    for key in changed { runtime.loadedExtension(at: key)?.announce() }
  }

  /// Every artifact that loads gets a record, which lists it in Settings and keeps its sidebar lists across launches. The lists are
  /// those of the build its runner loaded last.
  func recordLists(of loaded: LoadedExtension) {
    guard let contents = loaded.contents else { return }

    let path = loaded.folder.path
    let lists = contents.lists.map { TheseusCore.Mount(id: $0.id, title: $0.title, systemImage: $0.systemImage) }
    guard decisions.registry.artifacts[path]?.lists != lists else { return }

    editRegistry { $0.artifacts[path, default: .init()].lists = lists }
  }

  /// Turns off the artifact at `path` as crashed, which holds for this launch even when the registry can't be saved.
  func recordCrash(at path: String) { editRegistry(stopping: (path, true)) { _ in } }

  /// Turns off a library entry moved to the Trash and forgets its record.
  func forgetEntry(at path: String) { editRegistry(stopping: (path, false)) { $0.artifacts[path] = nil } }

  /// Turns off a linked app and forgets its approval before a reinstall that needs the user's approval again.
  func removeEntryForReinstall(at path: String) -> Bool { editRegistry(stopping: (path, false)) { $0.artifacts[path] = nil } }

  /// Saves an edit of the registry, with `stop` turning one artifact off even when the save fails.
  @discardableResult
  private func editRegistry(stopping stop: (path: String, crashed: Bool)? = nil, _ edit: (inout ExtensionRegistry) -> Void) -> Bool {
    runtime.followApprovals {
      let saved = decisions.edit(stopping: stop, edit)

      if let notice = decisions.notice { log.error("\(notice, privacy: .public)") }

      return saved
    }
  }
}

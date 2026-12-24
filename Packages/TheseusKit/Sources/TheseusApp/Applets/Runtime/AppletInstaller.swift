import AppKit
import ConversationKit
import TheseusCore

/// Installs applets from links into the library and updates them after the user agrees in the originating project window, and removes
/// them again. A linked applet gets the rules of any applet folder: a new one opens on the approval page, and an update that changes
/// its manifest or sources is judged as an outside edit would be.
@MainActor
public final class AppletInstaller {
  private unowned let runtime: AppletRuntime
  /// The open project windows.
  private let windows: () -> [ProjectWindowController]
  private let download = AppletDownload()
  private var opening: [String: String] = [:]

  init(runtime: AppletRuntime, windows: @escaping () -> [ProjectWindowController]) {
    self.runtime = runtime
    self.windows = windows
  }

  public func open(_ url: URL) async {
    weak let origin = frontWindow
    let hadOrigin = origin != nil

    do {
      guard let link = AppletLink(url) else { throw ToolFailure(String(localized: .appletLinkInvalid(address: url.absoluteString))) }
      guard origin?.current != nil else { throw ToolFailure(String(localized: .appletLinkNoWindow)) }

      if let pending = opening[link.id] {
        guard link.matchesAddress(pending) else { throw ToolFailure(String(localized: .appletLinkSourceMismatch)) }

        return
      }

      opening[link.id] = link.address
      defer { opening[link.id] = nil }

      let existing = try installedSource(for: link)
      if existing?.edited == true { return try await show(link.folder, in: try currentConversation(in: origin)) }

      let source = try await download.source(of: link)
      _ = try currentConversation(in: origin)
      try validateInstalledSource(existing, for: link)

      if existing?.matchesRef(of: source) == true, existing?.commit == source.commit { return try await show(link.folder, in: try currentConversation(in: origin)) }

      let staged = try await download.stage(link, commit: source.commit)
      defer { discard(staged.staging) }

      let candidate = staged.staging.appending(path: "applet", directoryHint: .isDirectory)
      try AppletImport.copy(from: staged.root, path: link.path, to: candidate)

      let check = try ManifestCheck(folder: candidate)
      guard check.grants.unknown.isEmpty else { throw ToolFailure(String(localized: .appletApprovalNewer)) }

      try validateInstalledSource(existing, for: link)

      if existing != nil {
        let agreed = await confirmUpdate(source, name: check.manifest.name, in: try currentConversation(in: origin))
        guard agreed else { return }

        try validateInstalledSource(existing, for: link)
      }

      let conversation = try currentConversation(in: origin)
      let path = ArtifactRegistry.key(for: link.folder)

      // Stopped first, so no save lands in the old folder between copying its data files and swapping the entry.
      do {
        runtime.stop(path)
        defer { if runtime.loadedApplet(at: path) != nil { runtime.start(link.folder) } }
        try install(candidate, link: link, source: source, updating: existing != nil)
      }

      try await show(link.folder, in: conversation)
    } catch {
      let alert = NSAlert()
      alert.messageText = String(localized: .appletLinkFailed)
      alert.informativeText = error.localizedDescription

      if let origin, windows().contains(where: { $0 === origin }), let window = origin.window {
        _ = await alert.beginSheetModal(for: window)
      } else if !hadOrigin {
        alert.runModal()
      } else {
        log.error("Opening linked applet failed: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  private func installedSource(for link: AppletLink) throws -> AppletSource? {
    let attributes: [FileAttributeKey: Any]

    do {
      attributes = try FileManager.default.attributesOfItem(atPath: link.entry.path)
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    }

    guard attributes[.type] as? FileAttributeType == .typeDirectory,
          try FileManager.default.attributesOfItem(atPath: link.folder.path)[.type] as? FileAttributeType == .typeDirectory,
          let source = try AppletSource.read(appletFolder: link.folder), link.matchesAddress(source.address) else {
      throw ToolFailure(String(localized: .appletLinkSourceMismatch))
    }

    return source
  }

  private func validateInstalledSource(_ existing: AppletSource?, for link: AppletLink) throws {
    guard try installedSource(for: link) == existing else { throw ToolFailure(String(localized: .appletLinkInstalledChanged)) }
  }

  private var frontWindow: ProjectWindowController? { windows().first { $0.window?.isKeyWindow == true } ?? windows().first }

  private func currentConversation(in origin: ProjectWindowController?) throws -> ConversationController {
    guard let origin, windows().contains(where: { $0 === origin }), origin.window != nil, let conversation = origin.current else {
      throw ToolFailure(String(localized: .appletLinkNoWindow))
    }

    return conversation
  }

  /// Stops an applet that came from a link, forgets its approval and moves its library entry, source record included, to the Trash.
  func removeLinkedApplet(_ folder: URL) throws {
    let folder = LocalArtifact.canonicalFolder(folder)

    guard try AppletSource.read(appletFolder: folder) != nil else { throw ToolFailure("This applet did not come from a link.") }

    try FileManager.default.trashItem(at: folder.deletingLastPathComponent(), resultingItemURL: nil)
    runtime.forgetApplet(folder)
  }

  /// Copies the applet's files into the library. An update replaces every file but the data files and records the applet already had
  /// in `data`, so the user's data stays.
  private func install(_ candidate: URL, link: AppletLink, source: AppletSource, updating: Bool) throws {
    let manager = FileManager.default
    let library = link.entry.deletingLastPathComponent()
    let entry = library.appending(path: ".install-\(UUID().uuidString)", directoryHint: .isDirectory)
    let next = entry.appending(path: "applet", directoryHint: .isDirectory)

    try manager.createDirectory(at: entry, withIntermediateDirectories: true)
    defer { discard(entry) }
    try source.write(in: entry)

    try manager.copyItem(at: candidate, to: next)

    guard updating else {
      try manager.moveItem(at: entry, to: link.entry)
      return
    }

    let data = ArtifactRoutes.dataFolder(of: link.folder)
    let isFolder = { (path: String) throws -> Bool in try manager.attributesOfItem(atPath: path)[.type] as? FileAttributeType == .typeDirectory }
    var names: [String] = []

    if try ArtifactRoutes.checkDataFolder(in: link.folder) {
      for name in try manager.contentsOfDirectory(atPath: data.path) {
        // A link in a collection's place is no folder here, so nothing outside `data` is copied.
        if ArtifactRoutes.isCollection(name), try isFolder(data.appending(path: name).path) {
          names += try manager.contentsOfDirectory(atPath: data.appending(path: name).path).map { "\(name)/\($0)" }
        } else {
          names.append(name)
        }
      }
    }

    for name in names where ArtifactRoutes.dataFile(name, in: link.folder) != nil {
      try ArtifactRoutes.checkDataFolder(in: next, creating: true)
      let target = ArtifactRoutes.dataFolder(of: next).appending(path: name)
      let parent = target.deletingLastPathComponent()

      if ArtifactRoutes.record(name) != nil, !manager.fileExists(atPath: parent.path) { try manager.createDirectory(at: parent, withIntermediateDirectories: false) }
      if ArtifactRoutes.record(name) != nil, try !isFolder(parent.path) { throw ToolFailure("\(parent.lastPathComponent) in the update is not a folder.") }
      if manager.fileExists(atPath: target.path) { try manager.removeItem(at: target) }

      try manager.copyItem(at: data.appending(path: name), to: target)
    }

    _ = try manager.replaceItemAt(link.entry, withItemAt: entry)
  }

  private func confirmUpdate(_ source: AppletSource, name: String, in conversation: ConversationController) async -> Bool {
    guard let window = conversation.window else { return false }

    let detail = source.approvalDescription + "\n\n" + String(localized: .appletLinkUpdateDetail)
    return await ConsentSheet.ask(String(localized: .appletLinkUpdateTitle(name: name)), detail: detail, confirm: String(localized: .appletLinkUpdate), in: window)
  }

  /// Shows the applet's first tab, which is its approval page until the user opens it.
  private func show(_ folder: URL, in conversation: ConversationController) async throws {
    conversation.window?.makeKeyAndOrderFront(nil)

    if runtime.trust.mayServe(folder) {
      try await conversation.showApplet(folder)
      return
    }

    let loaded = runtime.load(folder)
    conversation.viewer.show(runtime.address(of: loaded.folder, mount: ""), title: loaded.name)
  }

  private func discard(_ staging: URL) {
    do {
      try FileManager.default.removeItem(at: staging)
    } catch CocoaError.fileNoSuchFile {
    } catch {
      log.error("Staging folder \(staging.path, privacy: .public) not removed: \(error.localizedDescription, privacy: .public)")
    }
  }
}

extension AppletSource {
  /// The source and ref lines on an approval page or update sheet.
  var approvalDescription: String {
    let from = String(localized: .appletApprovalSource(address: address, commit: shortCommit))

    guard let resolvedRef, let isDefaultBranch else { return from + "\n" + String(localized: .appletApprovalUnverifiedRef(ref: ref ?? "HEAD")) }

    let ref = isDefaultBranch ? String(localized: .appletApprovalDefaultRef(ref: resolvedRef)) : String(localized: .appletApprovalOtherRef(ref: resolvedRef))
    return from + "\n" + ref
  }
}

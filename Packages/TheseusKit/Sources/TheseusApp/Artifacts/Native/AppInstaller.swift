import AppKit
import TheseusCore
import TheseusUI

/// Installs and updates apps from links after the user reviews their source and grants in the originating project window, and
/// removes them again.
@MainActor
public final class AppInstaller {
  private unowned let runtime: ArtifactRuntime
  /// The open project windows.
  private let windows: () -> [ProjectWindowController]
  private let download = AppDownload()
  private var opening: [String: String] = [:]

  init(runtime: ArtifactRuntime, windows: @escaping () -> [ProjectWindowController]) {
    self.runtime = runtime
    self.windows = windows
  }

  public func open(_ url: URL) async {
    weak var origin = frontWindow
    let hadOrigin = origin != nil

    do {
      guard let link = AppLink(url) else { throw ToolFailure(String(localized: .appLinkInvalid(address: url.absoluteString))) }
      guard origin?.current != nil else { throw ToolFailure(String(localized: .appLinkNoWindow)) }

      if let pending = opening[link.id] {
        guard link.matchesAddress(pending) else { throw ToolFailure(String(localized: .appLinkSourceMismatch)) }

        return
      }

      opening[link.id] = link.address
      defer { opening[link.id] = nil }

      let existing = try installedSource(for: link)
      if existing?.edited == true { return try await show(link.folder, in: try currentConversation(in: origin)) }

      let source = try await download.source(of: link)
      _ = try currentConversation(in: origin)
      try validateInstalledSource(existing, for: link)

      let sameRef = existing?.matchesRef(of: source) == true
      if sameRef, existing?.commit == source.commit { return try await show(link.folder, in: try currentConversation(in: origin)) }

      let staged = try await download.stage(link, commit: source.commit)
      defer { discard(staged.staging) }

      let candidate = staged.staging.appending(path: "app", directoryHint: .isDirectory)
      try AppImport.copy(from: staged.root, path: link.path, to: candidate)
      // The candidate sits in a temporary folder, so it has no source yet and a link's conversations are refused here.
      let check = try ManifestCheck(folder: candidate)
      guard !check.grants.allows(.conversations) else { throw ToolFailure(String(localized: .artifactApprovalLinkedConversations)) }
      guard check.grants.unknown.isEmpty else { throw ToolFailure(String(localized: .artifactApprovalNewer)) }

      try validateInstalledSource(existing, for: link)
      let currentManifest = existing == nil ? nil : try LocalArtifact.manifestData(in: link.folder)
      let requiresApproval = !sameRef || currentManifest != check.data || runtime.trust.approval(of: link.folder) == .unapproved

      guard await confirm(source, manifest: check.manifest, folder: link.folder, updating: existing != nil, requiresApproval: requiresApproval, in: try currentConversation(in: origin)) else { return }

      let conversation = try currentConversation(in: origin)
      try validateInstalledSource(existing, for: link)

      if !requiresApproval, try LocalArtifact.manifestData(in: link.folder) != check.data {
        throw ToolFailure(String(localized: .appLinkInstalledChanged))
      }

      try installLinkedApp(candidate, link: link, source: source, updating: existing != nil, requiresApproval: requiresApproval)

      if requiresApproval {
        try runtime.trust.approve(link.folder, expectedHash: check.hash, vouch: false)
        conversation.window?.makeKeyAndOrderFront(nil)
        _ = try await conversation.showNative(link.folder)
      } else {
        try await show(link.folder, in: conversation)
      }
    } catch {
      let alert = NSAlert()
      alert.messageText = String(localized: .appLinkFailed)
      alert.informativeText = error.localizedDescription

      if let origin, windows().contains(where: { $0 === origin }), let window = origin.window {
        _ = await alert.beginSheetModal(for: window)
      } else if !hadOrigin {
        alert.runModal()
      } else {
        log.error("Opening linked app failed: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  private func installedSource(for link: AppLink) throws -> AppSource? {
    let attributes: [FileAttributeKey: Any]

    do {
      attributes = try FileManager.default.attributesOfItem(atPath: link.entry.path)
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    }

    guard attributes[.type] as? FileAttributeType == .typeDirectory,
          try FileManager.default.attributesOfItem(atPath: link.folder.path)[.type] as? FileAttributeType == .typeDirectory,
          let source = try AppSource.read(appFolder: link.folder), link.matchesAddress(source.address) else {
      throw ToolFailure(String(localized: .appLinkSourceMismatch))
    }

    return source
  }

  private func validateInstalledSource(_ existing: AppSource?, for link: AppLink) throws {
    guard try installedSource(for: link) == existing else { throw ToolFailure(String(localized: .appLinkInstalledChanged)) }
  }

  private var frontWindow: ProjectWindowController? {
    windows().first { $0.window?.isKeyWindow == true } ?? windows().first
  }

  private func currentConversation(in origin: ProjectWindowController?) throws -> ConversationController {
    guard let origin, windows().contains(where: { $0 === origin }), origin.window != nil, let conversation = origin.current else {
      throw ToolFailure(String(localized: .appLinkNoWindow))
    }

    return conversation
  }

  /// Stops a linked app, removes the old approval when the new version needs the user's, and starts it again.
  private func installLinkedApp(_ candidate: URL, link: AppLink, source: AppSource, updating: Bool, requiresApproval: Bool) throws {
    let folder = link.folder
    let path = ExtensionRegistry.key(for: folder)

    // Stopped first, so no save lands in the old folder between copying its data files and swapping the entry.
    runtime.stop(path)
    defer { if runtime.loadedExtension(at: path) != nil { runtime.start(folder) } }
    try install(candidate, link: link, source: source, updating: updating)

    if requiresApproval {
      let saved = runtime.trust.removeEntryForReinstall(at: path)
      guard saved else {
        throw ToolFailure(runtime.trust.registryNotice ?? String(localized: .appLinkOldApprovalNotRemoved))
      }
    }
  }

  /// Stops an app that came from a link, forgets its approval and moves its library entry, source record included, to the Trash.
  func removeLinkedApp(_ folder: URL) throws {
    let folder = LocalArtifact.canonicalFolder(folder)

    guard try AppSource.read(appFolder: folder) != nil else { throw ToolFailure("This artifact has no linked app to remove.") }

    try FileManager.default.trashItem(at: folder.deletingLastPathComponent(), resultingItemURL: nil)
    runtime.forgetApp(folder)
  }

  /// Copies the app's files into the library. An update replaces every file but the data files and records the app already had in
  /// `data`, so the user's data stays.
  private func install(_ candidate: URL, link: AppLink, source: AppSource, updating: Bool) throws {
    let manager = FileManager.default
    let library = link.entry.deletingLastPathComponent()
    let entry = library.appending(path: ".install-\(UUID().uuidString)", directoryHint: .isDirectory)
    let next = entry.appending(path: "app", directoryHint: .isDirectory)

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

  private func confirm(_ source: AppSource, manifest: LocalArtifact.Manifest, folder: URL, updating: Bool, requiresApproval: Bool, in conversation: ConversationController) async -> Bool {
    guard let window = conversation.window else { return false }

    var lines = [source.approvalDescription]
    if updating { lines.append(String(localized: .appLinkUpdateDetail)) }
    if requiresApproval { lines += runtime.trust.approvalLines(for: folder, grants: manifest.grants) + [runtime.trust.sidebarApprovalLine(for: folder)] }

    let title = String(localized: updating ? .appLinkUpdateTitle(name: manifest.name) : .artifactApprovalTitle(name: manifest.name))
    return await ConsentSheet.ask(title, detail: lines.joined(separator: "\n\n"), confirm: String(localized: updating ? .appLinkUpdate : .artifactApprovalOpen), in: window)
  }

  private func show(_ folder: URL, in conversation: ConversationController) async throws {
    conversation.window?.makeKeyAndOrderFront(nil)

    if runtime.trust.approval(of: folder) == .on {
      try await conversation.showNative(folder)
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

extension AppSource {
  var approvalDescription: String {
    let from = String(localized: .artifactApprovalSource(address: address, commit: shortCommit))

    guard let resolvedRef, let isDefaultBranch else { return from + "\n" + String(localized: .artifactApprovalUnverifiedRef(ref: ref ?? "HEAD")) }

    let ref = isDefaultBranch ? String(localized: .artifactApprovalDefaultRef(ref: resolvedRef)) : String(localized: .artifactApprovalOtherRef(ref: resolvedRef))
    return from + "\n" + ref
  }
}

import AppKit
import TheseusCore

/// Opens linked apps after the user reviews their source and grants in the originating project window.
@MainActor
final class AppLinks {
  private unowned let app: AppDelegate
  private let download = AppDownload()
  private var opening: Set<String> = []

  init(app: AppDelegate) { self.app = app }

  func open(_ url: URL) async {
    let conversation = frontConversation

    do {
      guard let link = AppLink(url) else { throw ToolFailure(String(localized: .appLinkInvalid(address: url.absoluteString))) }
      guard let conversation else { throw ToolFailure(String(localized: .appLinkNoWindow)) }
      guard opening.insert(link.id).inserted else { return }
      defer { opening.remove(link.id) }

      let existing = try installedSource(for: link)
      if existing?.edited == true { return show(link.folder, in: conversation) }

      let source = try await download.source(of: link)
      try validateInstalledSource(existing, for: link)
      guard conversation.window != nil else { return }

      let sameRef = existing?.matchesRef(of: source) == true
      let loader = app.extensionLoader
      if sameRef, existing?.commit == source.commit { return show(link.folder, in: conversation) }

      let staged = try await download.stage(link, commit: source.commit)
      defer { discard(staged.staging) }

      let candidate = staged.staging.appending(path: "app", directoryHint: .isDirectory)
      try AppImport.copy(from: staged.root, path: link.path, to: candidate)
      let manifestData = try Data(contentsOf: LocalArtifact.manifestFile(in: candidate))
      let manifest = try JSONDecoder().decode(LocalArtifact.Manifest.self, from: manifestData)
      let grants = manifest.grants
      guard !grants.allows(.conversations) else { throw ToolFailure(String(localized: .artifactApprovalLinkedConversations)) }
      guard grants.unknown.isEmpty else { throw ToolFailure(String(localized: .artifactApprovalNewer)) }

      try validateInstalledSource(existing, for: link)
      let currentManifest = existing == nil ? nil : try Data(contentsOf: LocalArtifact.manifestFile(in: link.folder))
      let requiresApproval = !sameRef || currentManifest != manifestData || loader.approval(of: link.folder) == .unapproved

      guard await confirm(source, manifest: manifest, updating: existing != nil, requiresApproval: requiresApproval, in: conversation),
            conversation.window != nil else { return }

      try validateInstalledSource(existing, for: link)
      if !requiresApproval, try Data(contentsOf: LocalArtifact.manifestFile(in: link.folder)) != manifestData {
        throw ToolFailure(String(localized: .appLinkInstalledChanged))
      }

      try loader.installLinkedApp(link.folder, requiresApproval: requiresApproval) {
        try install(candidate, link: link, source: source, updating: existing != nil)
      }

      if requiresApproval { try loader.trust(link.folder, shared: true, expectedHash: LocalArtifact.hash(manifestData)) }

      show(link.folder, in: conversation)
    } catch {
      let alert = NSAlert()
      alert.messageText = String(localized: .appLinkFailed)
      alert.informativeText = error.localizedDescription

      if let window = conversation?.window {
        _ = await alert.beginSheetModal(for: window)
      } else if conversation == nil {
        alert.runModal()
      } else {
        log.error("Opening linked app failed: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  private func installedSource(for link: AppLink) throws -> AppSource? {
    do {
      _ = try FileManager.default.attributesOfItem(atPath: link.entry.path)
    } catch CocoaError.fileNoSuchFile {
      return nil
    }

    guard let source = try AppSource.read(appFolder: link.folder), link.matchesAddress(source.address) else {
      throw ToolFailure(String(localized: .appLinkSourceMismatch))
    }

    return source
  }

  private func validateInstalledSource(_ existing: AppSource?, for link: AppLink) throws {
    guard try installedSource(for: link) == existing else { throw ToolFailure(String(localized: .appLinkInstalledChanged)) }
  }

  private var frontConversation: ConversationController? {
    let key = app.windows.first { $0.window?.isKeyWindow == true } ?? app.windows.first
    return key?.current
  }

  /// Copies the app's files into the library. An update replaces every file but the top-level data files the app already had, so the
  /// user's data stays.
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

    for data in try manager.contentsOfDirectory(at: link.folder, includingPropertiesForKeys: nil) where data.pathExtension == "json" && data.lastPathComponent != "artifact.json" {
      let target = next.appending(path: data.lastPathComponent)

      if manager.fileExists(atPath: target.path) { try manager.removeItem(at: target) }

      try manager.copyItem(at: data, to: target)
    }

    _ = try manager.replaceItemAt(link.entry, withItemAt: entry)
  }

  private func confirm(_ source: AppSource, manifest: LocalArtifact.Manifest, updating: Bool, requiresApproval: Bool, in conversation: ConversationController) async -> Bool {
    guard let window = conversation.window else { return false }

    let alert = NSAlert()
    alert.messageText = String(localized: updating ? .appLinkUpdateTitle(name: manifest.name) : .artifactApprovalTitle(name: manifest.name))
    var lines = [source.approvalDescription]
    if updating { lines.append(String(localized: .appLinkUpdateDetail)) }
    if requiresApproval { lines += manifest.grants.approvalLines + [String(localized: .artifactApprovalSidebarMayAdd)] }
    alert.informativeText = lines.joined(separator: "\n\n")
    alert.addButton(withTitle: String(localized: updating ? .appLinkUpdate : .artifactApprovalOpen))
    alert.addButton(withTitle: String(localized: .commonCancel)).keyEquivalent = "\u{1b}"
    return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
  }

  private func show(_ folder: URL, in conversation: ConversationController) {
    let loader = app.extensionLoader
    let loaded = loader.load(folder)

    conversation.viewer.show(loader.address(of: loaded.folder, mount: ""), title: loaded.name)
    conversation.window?.makeKeyAndOrderFront(nil)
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

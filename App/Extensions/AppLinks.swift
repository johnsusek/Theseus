import AppKit
import TheseusCore

/// Opens linked apps after the user reviews their source and grants in the originating project window.
@MainActor
final class AppLinks {
  private unowned let app: AppDelegate
  private let download = AppDownload()
  private var opening: [String: String] = [:]

  init(app: AppDelegate) { self.app = app }

  func open(_ url: URL) async {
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
      let loader = app.extensionLoader
      if sameRef, existing?.commit == source.commit { return try await show(link.folder, in: try currentConversation(in: origin)) }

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

      guard await confirm(source, manifest: manifest, folder: link.folder, updating: existing != nil, requiresApproval: requiresApproval, in: try currentConversation(in: origin)) else { return }

      let conversation = try currentConversation(in: origin)
      try validateInstalledSource(existing, for: link)

      if !requiresApproval, try Data(contentsOf: LocalArtifact.manifestFile(in: link.folder)) != manifestData {
        throw ToolFailure(String(localized: .appLinkInstalledChanged))
      }

      try loader.installLinkedApp(link.folder, requiresApproval: requiresApproval) {
        try install(candidate, link: link, source: source, updating: existing != nil)
      }

      if requiresApproval {
        try loader.trust(link.folder, expectedHash: LocalArtifact.hash(manifestData), vouch: false)
        conversation.window?.makeKeyAndOrderFront(nil)
        _ = try await conversation.showNative(link.folder)
      } else {
        try await show(link.folder, in: conversation)
      }
    } catch {
      let alert = NSAlert()
      alert.messageText = String(localized: .appLinkFailed)
      alert.informativeText = error.localizedDescription

      if let origin, app.windows.contains(where: { $0 === origin }), let window = origin.window {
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
    app.windows.first { $0.window?.isKeyWindow == true } ?? app.windows.first
  }

  private func currentConversation(in origin: ProjectWindowController?) throws -> ConversationController {
    guard let origin, app.windows.contains(where: { $0 === origin }), origin.window != nil, let conversation = origin.current else {
      throw ToolFailure(String(localized: .appLinkNoWindow))
    }

    return conversation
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
    if requiresApproval { lines += app.extensionLoader.approvalLines(for: folder, grants: manifest.grants) + [app.extensionLoader.sidebarApprovalLine(for: folder)] }

    let title = String(localized: updating ? .appLinkUpdateTitle(name: manifest.name) : .artifactApprovalTitle(name: manifest.name))
    return await ConsentSheet.ask(title, detail: lines.joined(separator: "\n\n"), confirm: String(localized: updating ? .appLinkUpdate : .artifactApprovalOpen), in: window)
  }

  private func show(_ folder: URL, in conversation: ConversationController) async throws {
    let loader = app.extensionLoader
    conversation.window?.makeKeyAndOrderFront(nil)

    if loader.approval(of: folder) == .on {
      try await conversation.showNative(folder)
      return
    }

    let loaded = loader.load(folder)
    conversation.viewer.show(loader.address(of: loaded.folder, mount: ""), title: loaded.name)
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

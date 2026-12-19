import AppKit
import TheseusCore

/// Opens `theseus://github.com/...` links: fetches the app at the link's commit into the library, then shows its approval page in the
/// front project window. Nothing compiles until the user clicks Open there. Opening a link to an app already in the library offers its
/// source's newer commit, unless the user's agent edited the app.
@MainActor
final class AppLinks {
  private unowned let app: AppDelegate
  private let download = AppDownload()
  private var opening: Set<String> = []

  init(app: AppDelegate) { self.app = app }

  func open(_ url: URL) async {
    do {
      guard let link = AppLink(url) else { throw ToolFailure(String(localized: .appLinkInvalid(address: url.absoluteString))) }
      guard let conversation = frontConversation else { throw ToolFailure(String(localized: .appLinkNoWindow)) }

      guard opening.insert(link.id).inserted else { return }
      defer { opening.remove(link.id) }

      let existing = try AppSource.read(appFolder: link.folder)

      if existing?.edited == true { return show(link.folder, in: conversation) }

      let source = try await download.source(of: link)
      let requiresApproval = existing?.matchesRef(of: source) != true

      if let existing {
        if !requiresApproval, existing.commit == source.commit { return show(link.folder, in: conversation) }

        guard await confirmUpdate(source, link: link, in: conversation) else { return show(link.folder, in: conversation) }
      }

      let staged = try await download.stage(link, commit: source.commit)
      defer { discard(staged.staging) }

      guard try AppSource.read(appFolder: link.folder) == existing else {
        throw ToolFailure("The installed app changed while the update was downloading.")
      }

      try app.extensionLoader.installLinkedApp(link.folder, requiresApproval: requiresApproval) {
        try install(staged, link: link, source: source, updating: existing != nil)
      }
      show(link.folder, in: conversation)
    } catch {
      let alert = NSAlert()
      alert.messageText = String(localized: .appLinkFailed)
      alert.informativeText = error.localizedDescription
      alert.runModal()
    }
  }

  private var frontConversation: ConversationController? {
    let key = app.windows.first { $0.window?.isKeyWindow == true } ?? app.windows.first
    return key?.current
  }

  /// Copies the app's files into the library. An update replaces every file but the top-level data files the app already had, so the
  /// user's data stays.
  private func install(_ staged: AppDownload.Staged, link: AppLink, source: AppSource, updating: Bool) throws {
    let manager = FileManager.default
    let library = link.entry.deletingLastPathComponent()
    let entry = library.appending(path: ".install-\(UUID().uuidString)", directoryHint: .isDirectory)
    let next = entry.appending(path: "app", directoryHint: .isDirectory)

    try manager.createDirectory(at: entry, withIntermediateDirectories: true)
    defer { discard(entry) }
    try source.write(in: entry)

    try AppImport.copy(from: staged.root, path: link.path, to: next)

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

  private func confirmUpdate(_ source: AppSource, link: AppLink, in conversation: ConversationController) async -> Bool {
    let alert = NSAlert()
    alert.messageText = String(localized: .appLinkUpdateTitle(name: app.extensionLoader.name(of: link.folder)))
    alert.informativeText = source.approvalDescription + "\n" + String(localized: .appLinkUpdateDetail)
    alert.addButton(withTitle: String(localized: .appLinkUpdate))
    alert.addButton(withTitle: String(localized: .commonCancel))

    guard let window = conversation.window else { return alert.runModal() == .alertFirstButtonReturn }

    return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
  }

  /// Shows the app's first tab, which is its approval page until the user clicks Open.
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

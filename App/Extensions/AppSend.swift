import AppKit
import TheseusCore

/// `send_to_app`: files and text the user's agent hands an app become its data through Convert, a confined turn whose text never
/// returns to the agent. The data each send replaced is kept for one Undo Send.
extension ExtensionLoader {
  /// The largest file sent, in bytes.
  static let sentFileLimit = 1 << 20

  /// Sends `files` and `text` into the app in `folder` as `instruction` says, and returns the fixed line the agent gets.
  func send(files: [URL], text: String, instruction: String, to folder: URL, in window: ProjectWindowController) async throws -> String {
    let folder = folder.standardizedFileURL
    guard try LocalArtifact.read(folder).isNative else { throw ToolFailure("The folder does not contain a native artifact.") }

    let loaded = load(folder)

    try requireActive(loaded)
    guard !files.isEmpty || !text.isEmpty else { throw ToolFailure("send_to_app needs files or text to send.") }

    let grants = grants(of: folder)

    if isShared(folder), grants.allows(.fetch) {
      guard try await maySend(files: files, hasText: !text.isEmpty, name: loaded.name, hosts: grants.hosts, in: window) else { return "The user did not send the data." }

      try requireActive(loaded)
      guard self.grants(of: folder) == grants else { throw ToolFailure("The app's grant changed while the send was waiting.") }
    }

    let material = try files.map { url in
      let data = try Data(contentsOf: url)
      guard data.count <= Self.sentFileLimit else { throw ToolFailure("\(url.lastPathComponent) is larger than 1 MB.") }
      guard let contents = String(data: data, encoding: .utf8) else { throw ToolFailure("\(url.lastPathComponent) is not UTF-8 text.") }

      return AppConvert.Material(name: url.lastPathComponent, text: contents)
    } + (text.isEmpty ? [] : [AppConvert.Material(name: "text", text: text)])

    let snapshot = await Task.detached { ArtifactRoutes.dataFiles(in: folder) }.value
    let readFailures = snapshot.listingFailure.map { [$0] }
      ?? snapshot.failures.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }

    if !readFailures.isEmpty {
      let message = String(localized: .appSendDataUnreadable)

      if let sheetWindow = window.window {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = readFailures.joined(separator: "\n")
        _ = await alert.beginSheetModal(for: sheetWindow)
      } else {
        log.error("Send could not read the app’s data: \(readFailures.joined(separator: ", "), privacy: .private)")
      }

      throw ToolFailure(message)
    }

    let current = snapshot.files
    guard !current.isEmpty else { throw ToolFailure("The app has no data files to fill.") }

    let reply = try await AppAsk.confined(try AppConvert.prompt(instruction: instruction, material: material, data: current), systemPrompt: AppConvert.systemPrompt, for: folder.lastPathComponent, limit: .seconds(180))
    guard loadedExtension(at: folder.path) === loaded else { throw ToolFailure("This app was removed.") }
    try requireActive(loaded)
    guard self.grants(of: folder) == grants else { throw ToolFailure("The app's grant changed while the send was running.") }

    let limits = ArtifactDataLimits.artifact
    let changed = try AppConvert.changes(from: reply, current: current, fileLimit: limits.file, folderLimit: limits.folder ?? .max)

    let old = Dictionary(uniqueKeysWithValues: changed.keys.map { ($0, current[$0]) })
    let new = changed.mapValues { Optional($0) }

    // Recorded first, so files a failed write could not put back can still be undone.
    sends[folder.path] = (old: old, new: new)

    do {
      try await saveBatch(new, replacing: old, in: folder)
    } catch {
      let files = await Task.detached { ArtifactRoutes.dataFiles(in: folder).files }.value
      if !new.contains(where: { files[$0.key] == $0.value }) { sends[folder.path] = nil }

      throw error
    }

    if isShared(folder) {
      let files = changed.count == 1 ? "file" : "files"
      return "Updated \(changed.count) data \(files). The user can select the app and choose Edit > Undo Send."
    }

    return "The app's data now includes what was sent, in \(changed.keys.sorted().formatted(.list(type: .and))). The user can select the app and choose Edit > Undo Send."
  }

  /// Whether the last send into the app can still be undone.
  func canUndoSend(_ folder: URL) -> Bool { sends[folder.standardizedFileURL.path] != nil }

  /// Puts back the data files the last send replaced, unless one changed since. A file already put back counts as unchanged, so an
  /// undo that failed partway can run again.
  func undoSend(_ folder: URL) async throws {
    let folder = folder.standardizedFileURL
    guard let sent = sends[folder.path] else { return }

    let current = await Task.detached { ArtifactRoutes.dataFiles(in: folder).files }.value
    let pending = sent.new.filter { current[$0.key] != sent.old[$0.key] ?? nil }
    guard pending.allSatisfy({ current[$0.key] == $0.value }) else { throw ToolFailure(String(localized: .appSendChangedSince)) }

    try await saveBatch(sent.old.filter { pending[$0.key] != nil }, replacing: pending, in: folder)
    sends[folder.path] = nil
  }

  /// A shared app that connects to hosts could pass on what it gets, so the user decides on every send, whatever the permission mode.
  private func maySend(files: [URL], hasText: Bool, name: String, hosts: [String], in window: ProjectWindowController) async throws -> Bool {
    guard let sheetWindow = window.window else { throw ToolFailure("The window has closed.") }

    let alert = NSAlert()

    alert.messageText = String(localized: .appSendQuestion(name: name, hosts: hosts.formatted(.list(type: .and))))
    alert.informativeText = (files.map(\.path) + (hasText ? [String(localized: .appSendQuestionText)] : [])).joined(separator: "\n")
    alert.addButton(withTitle: String(localized: .appSendConfirm))
    alert.addButton(withTitle: String(localized: .commonCancel))
    return await alert.beginSheetModal(for: sheetWindow) == .alertFirstButtonReturn
  }
}

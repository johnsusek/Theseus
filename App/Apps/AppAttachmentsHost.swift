import Foundation
import TheseusCore
@_spi(Host) import TheseusExtensionKit

/// Theseus's side of an app's attachments: files dropped on its windows or handed to it otherwise are copied in, the list goes to the
/// app's process at load and after every change to the folder, and the kit's thumbnails and trash are answered here.
extension ExtensionLoader {
  /// Copies the file at `url` into the app in `folder`, such as a file attached to the app panel's prompt, and returns the copy's
  /// attachment. Claude reads its preview and writes its path into records.
  func importAttachment(at url: URL, into folder: URL) async throws -> AppAttachments.Attachment {
    let handle = try FileHandle(forReadingFrom: url)
    defer {
      do {
        try handle.close()
      } catch {
        log.error("Attachment source not closed: \(error.localizedDescription, privacy: .public)")
      }
    }

    return try await importAttachment(handle, named: url.lastPathComponent, into: folder)
  }

  /// A file dropped on one of the app's windows, which its shell opened. Returns the encoded attachment and its path in the app.
  func importAttachment(named name: String, from handle: FileHandle, into folder: URL) async throws -> (encoded: Data, path: String) {
    let attachment = try await importAttachment(handle, named: name, into: folder)

    return (try JSONEncoder().encode(Self.kitAttachment(attachment)), attachment.path)
  }

  private func importAttachment(_ handle: FileHandle, named name: String, into folder: URL) async throws -> AppAttachments.Attachment {
    guard AppBundle.isApp(folder) else { throw ToolFailure("Only an app takes attachments.") }

    let attachment = try await Task.detached { try AppAttachments(folder: folder).importFile(name: name, from: handle) }.value

    await sendAttachments(folder)
    return attachment
  }

  /// Sends the app's process its attachments with their unused flags, when the list changed since the last send.
  func sendAttachments(_ folder: URL) async {
    guard let (runner, store) = appProcess(of: folder) else { return }

    do {
      let encoded = try JSONEncoder().encode(try await store.attachments().map(Self.kitAttachment))
      guard appProcess(of: folder)?.runner === runner else { return }

      runner.setAttachments(encoded)
    } catch is CancellationError {
    } catch {
      log.error("Attachments of \(folder.path, privacy: .public) not listed: \(error.localizedDescription, privacy: .public)")
    }
  }

  private static func kitAttachment(_ attachment: AppAttachments.Attachment) -> TheseusAttachment {
    TheseusAttachment(path: attachment.path, name: attachment.name, added: attachment.added, bytes: attachment.bytes, isImage: attachment.isImage, isUnused: attachment.isUnused)
  }
}

import AppKit
import TheseusCore
import UniformTypeIdentifiers

extension PromptAttachment {
  /// The files on a pasteboard, which `loading` reads.
  package static func fileURLs(on pasteboard: NSPasteboard) -> [URL] {
    pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
  }

  /// An image on a pasteboard with no files (see `fileURLs`). A paste that also has text (`textWins`) pastes the text instead of the
  /// image, and text longer than `pastedTextLimit` comes as an attachment.
  package static func read(from pasteboard: NSPasteboard, textWins: Bool) -> [PromptAttachment] {
    if textWins, let text = pasteboard.string(forType: .string) {
      return text.count > pastedTextLimit ? [PromptAttachment(pastedText: text)] : []
    }

    for type in [UTType.png, .tiff, .jpeg] {
      guard let data = pasteboard.data(forType: NSPasteboard.PasteboardType(type.identifier)), let attachment = PromptAttachment(imageData: data, type: type) else { continue }

      return [attachment]
    }

    return []
  }

  /// Whether a drag carries anything `read` would attach, checked without reading the data.
  package static func canRead(_ pasteboard: NSPasteboard) -> Bool {
    pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) || pasteboard.availableType(from: [.png, .tiff, NSPasteboard.PasteboardType(UTType.jpeg.identifier)]) != nil
  }
}

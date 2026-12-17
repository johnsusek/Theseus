import Foundation

/// Unsent prompts, kept across launches: one draft per session, and one per project for its new conversation.
/// The text saves on every keystroke to defaults; attachments, which can hold images, save to their own file only when they change.
public enum Drafts {
  private static let key = "Drafts"
  /// Every draft's attachments, by draft id.
  nonisolated(unsafe) public static var attachmentsFile = URL.applicationSupportDirectory.appending(path: "Theseus/Draft Attachments.plist")

  public static func text(for id: String) -> String { (UserDefaults.standard.dictionary(forKey: key)?[id] as? String) ?? "" }

  public static func set(_ text: String, for id: String) {
    var all = UserDefaults.standard.dictionary(forKey: key) ?? [:]
    guard (all[id] as? String ?? "") != text else { return }

    all[id] = text.allSatisfy(\.isWhitespace) ? nil : text
    UserDefaults.standard.set(all, forKey: key)
  }

  public static func attachments(for id: String) -> [PromptAttachment] {
    do {
      return try allAttachments()[id] ?? []
    } catch {
      log.error("Draft attachments not read: \(error.localizedDescription, privacy: .public)")
      return []
    }
  }

  /// Leaves an unreadable file alone rather than replace every other draft's attachments.
  public static func setAttachments(_ attachments: [PromptAttachment], for id: String) {
    do {
      var all = try allAttachments()
      guard all[id] ?? [] != attachments else { return }

      all[id] = attachments.isEmpty ? nil : attachments
      try FileManager.default.createDirectory(at: attachmentsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
      try PropertyListEncoder().encode(all).write(to: attachmentsFile, options: .atomic)
    } catch {
      log.error("Draft attachments not saved: \(error.localizedDescription, privacy: .public)")
    }
  }

  private static func allAttachments() throws -> [String: [PromptAttachment]] {
    do {
      return try PropertyListDecoder().decode([String: [PromptAttachment]].self, from: Data(contentsOf: attachmentsFile))
    } catch CocoaError.fileReadNoSuchFile {
      return [:]
    }
  }
}

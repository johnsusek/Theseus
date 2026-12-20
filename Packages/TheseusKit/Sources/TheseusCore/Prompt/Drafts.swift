import Foundation
import TheseusStorage

/// Unsent prompts, kept across launches: one draft per session, and one per project for its new conversation.
/// The text saves on every keystroke to defaults; attachments, which can hold images, save to their own file only when they change.
public enum Drafts {
  private static let key = "Drafts"
  /// Every draft's attachments, by draft id.
  nonisolated(unsafe) public static var attachmentsFile = AppPaths.support.appending(path: "Draft Attachments.plist")
  private static var attachmentsStore: StoreFile<[String: [PromptAttachment]]> { StoreFile(attachmentsFile, format: .binaryPropertyList) }

  public static func text(for id: String) -> String { (UserDefaults.standard.dictionary(forKey: key)?[id] as? String) ?? "" }

  public static func set(_ text: String, for id: String) {
    var all = UserDefaults.standard.dictionary(forKey: key) ?? [:]
    guard (all[id] as? String ?? "") != text else { return }

    all[id] = text.allSatisfy(\.isWhitespace) ? nil : text
    UserDefaults.standard.set(all, forKey: key)
  }

  public static func attachments(for id: String) -> [PromptAttachment] {
    do {
      return try attachmentsStore.read()?[id] ?? []
    } catch {
      log.error("Draft attachments not read: \(error.localizedDescription, privacy: .public)")
      return []
    }
  }

  /// Leaves an unreadable file alone rather than replace every other draft's attachments.
  public static func setAttachments(_ attachments: [PromptAttachment], for id: String) {
    do {
      var all = try attachmentsStore.read() ?? [:]
      guard all[id] ?? [] != attachments else { return }

      all[id] = attachments.isEmpty ? nil : attachments
      try attachmentsStore.write(all)
    } catch {
      log.error("Draft attachments not saved: \(error.localizedDescription, privacy: .public)")
    }
  }
}

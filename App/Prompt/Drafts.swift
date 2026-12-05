import Foundation

/// Unsent prompt text, kept across launches: one draft per session, and one per project for its new conversation.
enum Drafts {
  private static let key = "Drafts"

  static func text(for id: String) -> String { (UserDefaults.standard.dictionary(forKey: key)?[id] as? String) ?? "" }

  static func set(_ text: String, for id: String) {
    var all = UserDefaults.standard.dictionary(forKey: key) ?? [:]
    guard (all[id] as? String ?? "") != text else { return }

    all[id] = text.allSatisfy(\.isWhitespace) ? nil : text
    UserDefaults.standard.set(all, forKey: key)
  }
}

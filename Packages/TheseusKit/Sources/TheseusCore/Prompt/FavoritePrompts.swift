import Foundation
import Observation
import TheseusStorage

/// A prompt kept to send again from the start screen: its text as sent, and a name when it was given one.
public struct FavoritePrompt: Codable, Equatable, Identifiable, Sendable {
  public let id: UUID
  public let text: String
  public var name: String?

  /// The name, else the text's first line that is not blank, trimmed.
  public var title: String {
    if let name { return name }

    let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
    return lines.first { !$0.isEmpty } ?? ""
  }
}

/// The prompts starred anywhere in the app, in the order starred, in `favorite-prompts.json` beside the workspace's records and
/// written on each change. Two texts are one favorite when they match with whitespace trimmed from both ends.
@MainActor @Observable
public final class FavoritePrompts {
  private var stored: StoredValue<[FavoritePrompt]>

  /// The favorites in the order starred.
  public var all: [FavoritePrompt] { stored.value }
  /// The file's read error, which blocks every save.
  public var readError: (any Error)? { stored.readError }
  /// The location of `favorite-prompts.json`.
  public var url: URL { stored.file.url }

  /// Reads `favorite-prompts.json` in `directory`.
  public init(directory: URL) { stored = StoredValue(StoreFile(directory.appending(path: "favorite-prompts.json")), default: []) }

  public func contains(_ text: String) -> Bool { index(of: text) != nil }

  /// Stars `text` at the end of the list, or removes the favorite it matches. A blank text is never a favorite.
  public func toggle(_ text: String) throws {
    var proposed = stored.value

    if let index = index(of: text) {
      proposed.remove(at: index)
    } else {
      guard !Self.key(text).isEmpty else { return }

      proposed.append(FavoritePrompt(id: UUID(), text: text))
    }

    try stored.save(proposed)
  }

  /// Names the favorite with `id`; a blank name clears it, so the title is the text's first line again.
  public func rename(_ id: UUID, to name: String) throws {
    guard let index = stored.value.firstIndex(where: { $0.id == id }) else { return }

    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    var proposed = stored.value
    proposed[index].name = name.isEmpty ? nil : name
    guard proposed != stored.value else { return }

    try stored.save(proposed)
  }

  public func remove(_ id: UUID) throws {
    guard stored.value.contains(where: { $0.id == id }) else { return }

    try stored.save(stored.value.filter { $0.id != id })
  }

  private func index(of text: String) -> Int? {
    let key = Self.key(text)
    return stored.value.firstIndex { Self.key($0.text) == key }
  }

  private static func key(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

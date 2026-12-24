import Foundation
import TheseusStorage

/// An unsent prompt: its text and the files, images and pasted text attached to it.
public struct Draft: Equatable, Sendable {
  /// The draft's text; empty when none.
  public var text = ""
  /// The tiles above the text.
  public var attachments: [PromptAttachment] = []
}

/// Whose draft: a session's, or a project's new conversation's before it sends its first prompt.
public enum DraftKey: Hashable, Sendable {
  /// The draft of the session with this id.
  case session(String)
  /// The draft of a conversation in `project` that has not sent its first prompt.
  case newConversation(project: URL)
}

/// One part of every draft, by session id and by the new conversation's project path.
struct DraftParts<Value: Codable & Sendable>: Codable, Sendable {
  var sessions: [String: Value] = [:]
  var projects: [String: Value] = [:]

  subscript(key: DraftKey) -> Value? {
    get {
      switch key {
      case .session(let id): sessions[id]
      case .newConversation(let project): projects[project.path]
      }
    }
    set {
      switch key {
      case .session(let id): sessions[id] = newValue
      case .newConversation(let project): projects[project.path] = newValue
      }
    }
  }
}

/// Unsent prompts, kept across launches beside the workspace's records. The text, which changes on every keystroke, is in
/// `draft-text.json`, written one second after the first change not yet written. The attachments, which can hold whole images and
/// PDFs, are in `draft-attachments.plist`, written only when a draft's attachments change. `flush()` writes both as the app quits.
@MainActor
public final class Drafts {
  private let texts: DebouncedValue<DraftParts<String>>
  private let attachments: DebouncedValue<DraftParts<[PromptAttachment]>>

  /// Both files, each with its read error, which blocks its writes.
  public var files: [(url: URL, readError: (any Error)?)] { [(texts.url, texts.readError), (attachments.url, attachments.readError)] }

  /// Reads both files in `directory`.
  public init(directory: URL) {
    texts = DebouncedValue(StoreFile(directory.appending(path: "draft-text.json")), default: DraftParts(), delay: .seconds(1))
    attachments = DebouncedValue(StoreFile(directory.appending(path: "draft-attachments.plist"), format: .binaryPropertyList), default: DraftParts(), delay: .zero)
  }

  /// The draft kept under `key`; an empty one when there is none.
  public subscript(key: DraftKey) -> Draft { Draft(text: texts.value[key] ?? "", attachments: attachments.value[key] ?? []) }

  /// Saves the draft's text a second later. Text that is only whitespace saves as none.
  public func setText(_ text: String, for key: DraftKey) {
    let text = text.allSatisfy(\.isWhitespace) ? "" : text
    guard text != self[key].text else { return }

    texts.change { $0[key] = text.isEmpty ? nil : text }
  }

  /// Saves the draft's attachments at once. No attachments removes the entry.
  public func setAttachments(_ attachments: [PromptAttachment], for key: DraftKey) {
    guard attachments != self[key].attachments else { return }

    self.attachments.change { $0[key] = attachments.isEmpty ? nil : attachments }
  }

  /// The sessions that have a draft.
  var sessionIds: Set<String> { Set(texts.value.sessions.keys).union(attachments.value.sessions.keys) }

  func forget(_ sessions: Set<String>) {
    if !sessions.isDisjoint(with: texts.value.sessions.keys) { texts.change { parts in parts.sessions = parts.sessions.filter { !sessions.contains($0.key) } } }

    if !sessions.isDisjoint(with: attachments.value.sessions.keys) { attachments.change { parts in parts.sessions = parts.sessions.filter { !sessions.contains($0.key) } } }
  }

  func flush() async {
    await texts.flush()
    await attachments.flush()
  }
}

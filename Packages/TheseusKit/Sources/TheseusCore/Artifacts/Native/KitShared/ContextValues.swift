import Foundation

// TheseusCore and the extension kit both compile this file, so Theseus and the runner read a context's requests as the same types;
// the kit shows its host parts only to its host.

/// The project of the window a view shows in.
public struct TheseusProject: Codable, Equatable, Sendable {
  public var name: String
  public var folder: URL

  #if !SWIFT_PACKAGE
  @_spi(Host)
  #endif
  public init(name: String, folder: URL) {
    self.name = name
    self.folder = folder
  }
}

/// A conversation of the window's project, as its sidebar lists it.
public struct TheseusConversation: Codable, Equatable, Sendable, Identifiable {
  public var id: String
  public var title: String
  public var lastActivity: Date
  /// A turn is running or waiting on the user.
  public var isRunning: Bool

  #if !SWIFT_PACKAGE
  @_spi(Host)
  #endif
  public init(id: String, title: String, lastActivity: Date, isRunning: Bool) {
    self.id = id
    self.title = title
    self.lastActivity = lastActivity
    self.isRunning = isRunning
  }
}

/// One message of a conversation's transcript: a prompt, or what Claude wrote and the tools it used until the next prompt.
public struct TheseusMessage: Codable, Equatable, Sendable {
  public enum Role: String, Codable, Sendable {
    case user, assistant
  }

  public var role: Role
  public var text: String
  public var toolUses: [TheseusToolUse]

  #if !SWIFT_PACKAGE
  @_spi(Host)
  #endif
  public init(role: Role, text: String, toolUses: [TheseusToolUse] = []) {
    self.role = role
    self.text = text
    self.toolUses = toolUses
  }
}

public struct TheseusToolUse: Codable, Equatable, Sendable {
  public var name: String
  /// The tool's input as JSON.
  public var input: String
  /// Nil while the tool runs.
  public var result: String?

  #if !SWIFT_PACKAGE
  @_spi(Host)
  #endif
  public init(name: String, input: String, result: String?) {
    self.name = name
    self.input = input
    self.result = result
  }
}

/// What `TheseusContext.events` yields.
public enum TheseusEvent: Equatable, Sendable {
  /// A turn of the conversation with this id stopped running.
  case turnFinished(conversation: String)
  /// A conversation was added, removed or renamed.
  case conversationsChanged
}

/// A window as Theseus sends it to the runner, which keeps it in an `ExtensionWindow`.
#if !SWIFT_PACKAGE
@_spi(Host)
#endif
public struct WindowSnapshot: Codable, Equatable, Sendable {
  public var project: TheseusProject
  public var conversations: [TheseusConversation]
  public var current: String?

  public init(project: TheseusProject, conversations: [TheseusConversation], current: String?) {
    self.project = project
    self.conversations = conversations
    self.current = current
  }
}

/// What a context asks of Theseus on behalf of a view in one window.
#if !SWIFT_PACKAGE
@_spi(Host)
#endif
public enum ContextRequest: Codable, Sendable {
  case transcript(conversation: String)
  case send(prompt: String, conversation: String)
  case startConversation(prompt: String)
  case insertIntoPrompt(String)
  case open(URL)
  case openConversation(String)
  case openTab(String)
  case showList(String)
  case openWindow(String)
  case fetch(TheseusRequest)
  case ask(String)
  case copy(String)
  /// JPEG data of an app's attachment, at most `size` pixels on the long edge.
  case thumbnail(path: String, size: Int)
  case trashAttachment(String)
}

/// An HTTPS request an app makes through `theseus.fetch`, to a host its artifact.json lists under `fetch`'s `hosts`.
public struct TheseusRequest: Codable, Sendable {
  public var url: URL
  public var method: String
  public var headers: [String: String]
  public var body: Data?

  public init(url: URL, method: String = "GET", headers: [String: String] = [:], body: Data? = nil) {
    self.url = url
    self.method = method
    self.headers = headers
    self.body = body
  }
}

/// What a `theseus.fetch` request got back.
public struct TheseusResponse: Codable, Sendable {
  public var status: Int
  public var headers: [String: String]
  public var body: Data

  public init(status: Int, headers: [String: String], body: Data) {
    self.status = status
    self.headers = headers
    self.body = body
  }
}

import Foundation
import Observation
import SwiftUI

/// What Theseus does for an artifact's context, implemented by the runner for each artifact and window it shows in.
@_spi(Host)
@MainActor
public protocol ExtensionHost: AnyObject, Sendable {
  func log(_ line: String)
  func write(_ name: String, _ data: Data, replacing expected: Data?) async throws
  /// Sends a request to Theseus and returns its JSON reply.
  func request(_ request: ContextRequest) async throws -> Data
}

/// An artifact's way to Theseus in one window. Views read it as `@Environment(\.theseus)`. The project, conversations and
/// conversation shown are those of the window the view is in; data files and the console are the artifact's, shared by every window.
@MainActor @Observable
public final class TheseusContext {
  @ObservationIgnored nonisolated private let host: (any ExtensionHost)?
  @ObservationIgnored nonisolated let data: ExtensionData
  @ObservationIgnored nonisolated private let window: ExtensionWindow
  @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]
  /// Observed, so views reading the project draw again when an approval changes the capabilities.
  private var granted: Set<String> = []
  /// The members read without their capability, each logged once.
  @ObservationIgnored private var refused: Set<String> = []

  @_spi(Host) public init(host: any ExtensionHost, data: ExtensionData, window: ExtensionWindow) {
    self.host = host
    self.data = data
    self.window = window
  }

  /// The context of a view that the runner did not load, such as a preview, which does nothing.
  nonisolated init() {
    host = nil
    data = ExtensionData()
    window = ExtensionWindow()
  }

  nonisolated static let unloaded = TheseusContext()

  /// The capabilities Theseus granted the artifact, as declared in its artifact.json. Theseus checks requests too.
  @_spi(Host) public var capabilities: Set<String> {
    get { granted }
    set { granted = newValue }
  }

  /// The window's project, nil until Theseus has sent it. Needs the `conversations` capability.
  public var project: TheseusProject? { declares("project") ? window.snapshot?.project : nil }

  /// The project's conversations, the most recently active first. Subagents and archived conversations are left out. Needs the
  /// `conversations` capability.
  public var conversations: [TheseusConversation] { declares("conversations") ? window.snapshot?.conversations ?? [] : [] }

  /// The conversation the window shows, nil for a new one that has not sent a prompt. Needs the `conversations` capability.
  public var currentConversation: TheseusConversation? {
    guard declares("currentConversation"), let current = window.snapshot?.current else { return nil }

    return window.snapshot?.conversations.first { $0.id == current }
  }

  /// Turns finishing and the conversation list changing in the window's project. Each read makes a new stream, which ends when the
  /// window closes or the task iterating it is cancelled. Needs the `conversations` capability; without it the stream ends at once.
  public var events: AsyncStream<TheseusEvent> {
    guard declares("events") else { return AsyncStream { $0.finish() } }

    return window.events()
  }

  /// The conversation's prompts and replies, read from disk when Theseus has not loaded it. Needs the `conversations` capability.
  public func transcript(of conversation: TheseusConversation.ID) async throws -> [TheseusMessage] {
    guard let host else { throw ContextFailure(message: "This view is not running in Theseus.") }

    let request = ContextRequest.transcript(conversation: conversation)
    guard declares(request.name) else { throw ContextFailure(message: Self.refusal(request.name)) }

    return try JSONDecoder().decode([TheseusMessage].self, from: try await host.request(request))
  }

  /// Sends a prompt to a conversation of the window's project, showing it in the window when no window has it open. A failure is
  /// logged to the console.
  public func send(_ prompt: String, to conversation: TheseusConversation.ID) { perform(.send(prompt: prompt, conversation: conversation)) }

  /// Starts a conversation in the window's project with a prompt, and shows it.
  public func startConversation(prompt: String) { perform(.startConversation(prompt: prompt)) }

  /// Adds text to the end of the shown conversation's prompt without sending it.
  public func insertIntoPrompt(_ text: String) { perform(.insertIntoPrompt(text)) }

  /// Opens a file, or an http or https page, in the shown conversation's Viewer.
  public func open(_ url: URL) { perform(.open(url)) }

  /// Opens one of the artifact's own Viewer tabs, by its id, in the shown conversation's Viewer.
  public func open(tab: String) { perform(.openTab(tab)) }

  /// Shows one of the artifact's own sidebar lists, by its id, in the window's sidebar.
  public func show(list: String) { perform(.showList(list)) }

  /// Runs async work that is cancelled when the artifact reloads, is turned off or its window closes.
  @discardableResult
  public func task(_ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
    let id = UUID()
    let task = Task { [weak self] in
      await operation()
      self?.tasks[id] = nil
    }

    tasks[id] = task
    return task
  }

  /// Adds a line to the artifact's console, which Claude reads with read_console_messages. `print` goes to the runner's output,
  /// which nothing reads.
  public func log(_ line: String) { host?.log(line) }

  @_spi(Host) public func cancelTasks() {
    for task in tasks.values { task.cancel() }

    tasks = [:]
  }

  /// Whether the artifact declared the capability `member` needs. A member read without it logs that once and gets nothing.
  private func declares(_ member: String) -> Bool {
    guard host != nil, !granted.contains("conversations") else { return true }

    if refused.insert(member).inserted { log(Self.refusal(member)) }

    return false
  }

  static func refusal(_ member: String) -> String { "\(member) needs \"conversations\" under \"capabilities\" in artifact.json." }

  private func perform(_ request: ContextRequest) {
    guard let host, request.capability == nil || declares(request.name) else { return }

    Task {
      do {
        _ = try await host.request(request)
      } catch {
        host.log("\(request.name) failed: \(error.localizedDescription)")
      }
    }
  }
}

struct ContextFailure: LocalizedError {
  let message: String
  var errorDescription: String? { message }
}

extension ContextRequest {
  /// The member that made the request, for the console.
  var name: String {
    switch self {
    case .transcript: "transcript(of:)"
    case .send: "send(_:to:)"
    case .startConversation: "startConversation(prompt:)"
    case .insertIntoPrompt: "insertIntoPrompt(_:)"
    case .open: "open(_:)"
    case .openTab: "open(tab:)"
    case .showList: "show(list:)"
    }
  }

  /// The capability the request needs, nil for one every artifact may make. Theseus checks the same.
  @_spi(Host) public var capability: String? {
    switch self {
    case .transcript, .send, .startConversation, .insertIntoPrompt: "conversations"
    case .open, .openTab, .showList: nil
    }
  }
}

extension EnvironmentValues {
  @Entry public var theseus = TheseusContext.unloaded
}

@_spi(Host)
extension Artifact {
  /// What `body` declares, in its order.
  public var contributions: [any Contribution] {
    let contribution: any Contribution = body

    return (contribution as? ContributionGroup)?.parts ?? [contribution]
  }
}

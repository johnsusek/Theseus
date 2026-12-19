import Foundation
import Observation
import SwiftUI

/// What Theseus does for an extension's context, implemented by the runner for each extension and window it shows in.
@_spi(Host)
@MainActor
public protocol ExtensionHost: AnyObject, Sendable {
  func log(_ line: String)
  func write(_ name: String, _ data: Data, replacing expected: Data?) async throws
  /// Sends a request to Theseus and returns its JSON reply.
  func request(_ request: ContextRequest) async throws -> Data
}

/// An extension's way to Theseus in one window. Views read it as `@Environment(\.theseus)`. The project, conversations and
/// conversation shown are those of the window the view is in; storage and the console are the extension's, shared by every window.
@MainActor @Observable
public final class TheseusContext {
  @ObservationIgnored nonisolated private let host: (any ExtensionHost)?
  @ObservationIgnored nonisolated let data: ExtensionData
  @ObservationIgnored nonisolated private let window: ExtensionWindow
  @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]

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

  /// The window's project, nil until Theseus has sent it.
  public var project: TheseusProject? { window.snapshot?.project }

  /// The project's conversations, the most recently active first. Subagents and archived conversations are left out.
  public var conversations: [TheseusConversation] { window.snapshot?.conversations ?? [] }

  /// The conversation the window shows, nil for a new one that has not sent a prompt.
  public var currentConversation: TheseusConversation? {
    guard let current = window.snapshot?.current else { return nil }

    return conversations.first { $0.id == current }
  }

  /// Turns finishing and the conversation list changing in the window's project. Each read makes a new stream, which ends when the
  /// window closes or the task iterating it is cancelled.
  public var events: AsyncStream<TheseusEvent> { window.events() }

  /// The conversation's prompts and replies, read from disk when Theseus has not loaded it.
  public func transcript(of conversation: TheseusConversation.ID) async throws -> [TheseusMessage] {
    guard let host else { throw ContextFailure(message: "This view is not running in Theseus.") }

    return try JSONDecoder().decode([TheseusMessage].self, from: try await host.request(.transcript(conversation: conversation)))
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

  /// Opens one of the extension's own Viewer tabs, by its id, in the shown conversation's Viewer.
  public func open(tab: String) { perform(.openTab(tab)) }

  /// Shows one of the extension's own sidebar lists, by its id, in the window's sidebar.
  public func show(list: String) { perform(.showList(list)) }

  /// Codable values by key, kept in the extension's `data/` folder and surviving reloads.
  public var storage: TheseusStorage { TheseusStorage(data: data) }

  /// Runs async work that is cancelled when the extension reloads, is turned off or its window closes.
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

  /// Adds a line to the extension's console, which Claude reads with read_console_messages. `print` goes to the runner's output,
  /// which nothing reads.
  public func log(_ line: String) { host?.log(line) }

  @_spi(Host) public func cancelTasks() {
    for task in tasks.values { task.cancel() }

    tasks = [:]
  }

  private func perform(_ request: ContextRequest) {
    guard let host else { return }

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
}

extension EnvironmentValues {
  @Entry public var theseus = TheseusContext.unloaded
}

@_spi(Host)
extension TheseusExtension {
  /// What `body` declares, in its order.
  public var contributions: [any Contribution] {
    let contribution: any Contribution = body

    return (contribution as? ContributionGroup)?.parts ?? [contribution]
  }
}

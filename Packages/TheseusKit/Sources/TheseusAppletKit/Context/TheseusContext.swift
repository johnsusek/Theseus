import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers
#if SWIFT_PACKAGE
import TheseusCore
#endif

/// What Theseus does for an applet's context, implemented by the runner for each applet and window it shows in.
@_spi(Host)
@MainActor
public protocol AppletHost: AnyObject, Sendable {
  /// Adds a line to the applet's console.
  func log(_ line: String)
  /// Writes `data` to the data file `name` if the file still holds `expected`.
  func write(_ name: String, _ data: Data, replacing expected: Data?) async throws
  /// Removes a record that still holds `expected`.
  func remove(_ name: String, replacing expected: Data?) async throws
  /// Hands Theseus the encoded unsaved edits, or empty data once none are left.
  func keepDrafts(_ drafts: Data)
  /// Sends a request to Theseus and returns its reply: picked files as a property list, anything else as JSON.
  func request(_ request: ContextRequest) async throws -> Data
}

/// An applet's way to Theseus in one window. Views read it as `@Environment(\.theseus)`. Prompts and tabs are those of the
/// window the view is in; data files and the console are the applet's, shared by every window.
@MainActor @Observable
public final class TheseusContext {
  @ObservationIgnored nonisolated let host: (any AppletHost)?
  @ObservationIgnored nonisolated let data: AppletData
  @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]
  private var granted: Set<AppletCapability> = []
  /// The members called without their capability, each logged once.
  @ObservationIgnored private var refused: Set<String> = []

  /// Makes the context of one window, whose requests go to `host`.
  @_spi(Host) public init(host: any AppletHost, data: AppletData) {
    self.host = host
    self.data = data
  }

  /// The context of a view that the runner did not load, such as a preview, which does nothing.
  nonisolated init() {
    host = nil
    data = AppletData()
  }

  nonisolated static let unloaded = TheseusContext()

  /// The capabilities Theseus granted the applet, as declared in its applet.json. Theseus checks requests too.
  @_spi(Host) public var capabilities: Set<AppletCapability> {
    get { granted }
    set { granted = newValue }
  }

  /// After a click or keystroke, asks the user to insert text in the current draft. The draft can hold up to 64 KB.
  public func insertIntoPrompt(_ text: String) { perform(.insertIntoPrompt(text)) }

  /// After a click or keystroke, asks the user to send up to 64 KB of text to every conversation that watches this applet, where it
  /// starts a turn. Claude takes the text as the applet's data, not as the user's instruction. A conversation in the middle of a turn
  /// takes it when the turn ends, and one the user stopped takes it after their next message. Fails when no conversation watches the
  /// applet. Up to 10 a minute.
  public func sendToClaude(_ text: String) { perform(.sendToClaude(text)) }

  /// After a click or keystroke, asks the user to open an HTTP or HTTPS link in the Viewer. SwiftUI's `Link` and `openURL` use the same sheet.
  public func open(_ url: URL) { perform(.open(url)) }

  /// Asks Claude a question and returns its answer. Claude has no tools, no files and nothing of the user's projects, only `prompt`.
  /// Needs the `ask` capability; an applet gets 50 a day.
  public func ask(_ prompt: String) async throws -> String {
    guard let host else { throw ContextFailure(message: "This view is not running in Theseus.") }

    let call = ContextRequest.ask(prompt)
    try admit(call)

    do {
      return try JSONDecoder().decode(String.self, from: try await host.request(call))
    } catch {
      log("ask(_:) failed: \(error.localizedDescription)")
      throw error
    }
  }

  /// After a click or keystroke, asks the user to replace the clipboard with up to 64 KB of UTF-8 text.
  public func copy(_ text: String) { perform(.copy(text)) }

  /// Asks the user for files in an open panel and returns copies of them, empty when they cancel. `types` are the ones they can pick, any
  /// when empty. Call it after a click or keystroke in this applet; each interaction permits one request. It throws, with no file sent,
  /// when the files are larger than 32 MB together. Theseus keeps nothing, so write what should last to the applet's data.
  public func pickFiles(types: [UTType] = [], multiple: Bool = false) async throws -> [PickedFile] {
    guard let host else { throw ContextFailure(message: "This view is not running in Theseus.") }

    do {
      return try await PickedFile.decode(host.request(.pickFiles(types: types.map(\.identifier), multiple: multiple)))
    } catch {
      log("pickFiles(types:multiple:) failed: \(error.localizedDescription)")
      throw error
    }
  }

  /// Opens one of the applet's own Viewer tabs, by its id, in the shown conversation's Viewer.
  public func open(tab: String) { perform(.openTab(tab)) }

  /// Runs async work that is cancelled when the applet reloads, is turned off or its window closes.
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

  /// Adds a line to the applet's console, which Claude reads with read_console_messages. `print` goes to the runner's output,
  /// which nothing reads.
  public func log(_ line: String) { host?.log(line) }

  /// Cancels every task `task(_:)` started.
  @_spi(Host) public func cancelTasks() {
    for task in tasks.values { task.cancel() }

    tasks = [:]
  }

  /// Whether the applet declared the capability `member` needs. A member called without it logs that once and does nothing.
  private func declares(_ member: String, _ capability: AppletCapability) -> Bool {
    guard host != nil, !granted.contains(capability) else { return true }

    if refused.insert(member).inserted { log(Self.refusal(member, needs: capability)) }

    return false
  }

  /// Throws for a request whose capability the applet did not declare.
  private func admit(_ request: ContextRequest) throws {
    guard let capability = request.capability, !declares(request.name, capability) else { return }

    throw ContextFailure(message: Self.refusal(request.name, needs: capability))
  }

  static func refusal(_ member: String, needs capability: AppletCapability) -> String { "\(member) needs \"\(capability.rawValue)\" under \"capabilities\" in applet.json." }

  func perform(_ request: ContextRequest) {
    guard let host, request.capability.map({ declares(request.name, $0) }) ?? true else { return }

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

#if !SWIFT_PACKAGE
extension ContextRequest {
  var name: String { member.name }

  /// Theseus refuses the request unless it granted this capability.
  @_spi(Host) public var capability: AppletCapability? { member.capability }
}
#endif

extension EnvironmentValues {
  /// The applet's context in the view's window. Outside Theseus, as in a preview, it does nothing.
  @Entry public var theseus = TheseusContext.unloaded
}

@_spi(Host)
extension Applet {
  /// What `body` declares, in its order.
  public var contributions: [any Contribution] {
    let contribution: any Contribution = body

    return (contribution as? ContributionGroup)?.parts ?? [contribution]
  }
}

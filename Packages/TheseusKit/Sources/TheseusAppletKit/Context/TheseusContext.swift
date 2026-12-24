import Foundation
import Observation
import SwiftUI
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
  /// Sends a request to Theseus and returns its JSON reply.
  func request(_ request: ContextRequest) async throws -> Data
}

/// An applet's way to Theseus in one window. Views read it as `@Environment(\.theseus)`. Prompts, tabs and lists are those of the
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

  /// Adds up to 64 KB of text to the end of the shown conversation's prompt without sending it, after a click or keystroke in this
  /// applet; for an applet in the Dock, the prompt of its Claude panel, which then shows. Each interaction in a Viewer tab permits one
  /// request.
  public func insertIntoPrompt(_ text: String) { perform(.insertIntoPrompt(text)) }

  /// Opens an http or https page in the shown conversation's Viewer. Needs the `open` capability. SwiftUI's `Link` and `openURL`
  /// come here too, since the runner cannot open URLs itself.
  public func open(_ url: URL) { perform(.open(url)) }

  /// Makes an HTTPS request to a host listed under `fetch`'s `hosts` in applet.json, with no cookies or stored credentials. Needs the
  /// `fetch` capability. Responses stop at 10 MB and 30 seconds, and an applet has at most four requests running at once.
  public func fetch(_ request: TheseusRequest) async throws -> TheseusResponse {
    guard let host else { throw ContextFailure(message: "This view is not running in Theseus.") }

    let call = ContextRequest.fetch(request)
    try admit(call)

    do {
      return try JSONDecoder().decode(TheseusResponse.self, from: try await host.request(call))
    } catch {
      log("fetch(_:) of \(request.url.absoluteString) failed: \(error.localizedDescription)")
      throw error
    }
  }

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

  /// Puts up to 64 KB of UTF-8 text on the clipboard after a click or keystroke in this applet. Each interaction permits one request.
  public func copy(_ text: String) { perform(.copy(text)) }

  /// Fetches `url` with GET.
  public func fetch(_ url: URL) async throws -> TheseusResponse { try await fetch(TheseusRequest(url: url)) }

  /// Opens one of the applet's own Viewer tabs, by its id, in the shown conversation's Viewer.
  public func open(tab: String) { perform(.openTab(tab)) }

  /// Shows one of the applet's own sidebar lists, by its id, in the window's sidebar.
  public func show(list: String) { perform(.showList(list)) }

  /// Opens one of an applet's own windows, by its `AppletWindow` id, or brings it to the front when it is open.
  public func openWindow(id: String) { perform(.openWindow(id)) }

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

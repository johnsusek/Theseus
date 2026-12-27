import ClaudeEngine
import ClaudeWorkspace
import ConversationKit
import Foundation
import TheseusCore

/// The conversations that watch applets, for this launch. A change made in an applet's view starts no turn: the conversation hears of it
/// in its next applet tool result. Only `sendToClaude` starts a turn, and one the user stopped waits for their next message.
@MainActor @Observable
final class AppletWatches {
  /// How many times an applet may send in a minute.
  static let sendsPerMinute = 10

  @ObservationIgnored private unowned let runtime: AppletRuntime
  @ObservationIgnored private unowned let services: AppServices
  @ObservationIgnored private var list = AppletWatchList()
  /// The ids of the sessions the list holds sends for.
  private var waiting: Set<String> = []

  init(runtime: AppletRuntime, services: AppServices) {
    self.runtime = runtime
    self.services = services
    keepCurrent(self) { $0.deliverWaiting() }
  }

  // MARK: Watching

  /// Starts a watch on an applet of the session's project that the user lets Claude read and control. Any other is left alone, which
  /// returns false.
  @discardableResult
  func start(_ folder: URL, by session: Session) -> Bool {
    guard AppletRuntime.isInScope(folder, project: session.project?.path ?? session.workingDirectory), runtime.trust.isVouched(folder) else { return false }

    list.start(LibraryRegistry.key(for: folder), by: session.id)
    return true
  }

  func stop(_ folder: URL, by session: Session) -> Bool { list.stop(LibraryRegistry.key(for: folder), by: session.id) }

  /// The folders the session watches, whether or not Claude may still read them.
  func folders(watchedBy session: Session) -> [URL] { list.applets(watchedBy: session.id).map { URL(filePath: $0, directoryHint: .isDirectory) } }

  func forget(_ path: String) { list.forget(path) }

  /// The applet wrote or removed the data file `name`.
  func mark(_ name: String, in folder: URL) {
    forgetGoneSessions()
    list.mark(name, in: LibraryRegistry.key(for: folder))
  }

  /// Ends the watches of sessions the workspace no longer has, so what they collect stops growing.
  private func forgetGoneSessions() {
    for session in list.sessions where services.workspace.session(session) == nil {
      list.forget(session: session)
      waiting.remove(session)
    }
  }

  /// Runs one of the session's applet tools and opens its result with what changed in the applets it watches. After a tool that fails,
  /// the changes wait for the next.
  func reporting(to session: Session, _ tool: () async throws -> HostToolResult) async throws -> HostToolResult {
    var result = try await tool()

    if let notice = list.takeNotice(for: session.id, name: vouchedName) { result.text = "\(notice)\n\n\(result.text)" }

    return result
  }

  private func vouchedName(_ path: String) -> String? {
    let folder = URL(filePath: path, directoryHint: .isDirectory)
    return runtime.trust.isVouched(folder) ? runtime.name(of: folder) : nil
  }

  // MARK: Sends

  /// Hands text the user sent from an applet to every conversation watching it, each of which takes it once it is idle.
  func send(_ text: String, from loaded: LoadedApplet) throws {
    let path = loaded.folder.path
    guard runtime.trust.isVouched(loaded.folder) else { throw ToolFailure("Claude may not read this applet.") }

    forgetGoneSessions()

    let sessions = list.sessions(watching: path).filter { services.workspace.session($0)?.isArchived == false }
    guard !sessions.isEmpty else { throw ToolFailure("No conversation is watching this applet.") }

    let minute = Int(Date.now.timeIntervalSince1970 / 60)

    if loaded.sendBudget.minute != minute { loaded.sendBudget = (minute, 0) }

    guard loaded.sendBudget.count < Self.sendsPerMinute else { throw ToolFailure("An applet can send to Claude \(Self.sendsPerMinute) times a minute.") }

    loaded.sendBudget.count += 1
    let holding = sessions.filter { list.hold(text, from: path, for: $0) }

    waiting.formUnion(holding)
    guard holding.count == sessions.count else { throw ToolFailure("A conversation watching this applet already has 64 KB waiting from it.") }
  }

  /// Runs again whenever a waiting session's state changes.
  private func deliverWaiting() {
    for session in waiting.compactMap(services.workspace.session) where isReady(session) {
      waiting.remove(session.id)
      Task { await deliver(to: session) }
    }
  }

  /// An edited prompt takes the conversation back to before it, which would drop a turn started meanwhile.
  private func isReady(_ session: Session) -> Bool {
    guard !session.isArchived, !session.activityState.isBusy, !session.isStoppedByUser else { return false }

    let conversation = services.windows.conversation(for: session)
    return conversation?.edit == nil && conversation?.rewinding == nil
  }

  private func deliver(to session: Session) async {
    var taken: [(applet: String, texts: [String])] = []

    do {
      let live = try await services.workspace.open(session, configure: SessionOptions.configureLaunch)

      // Opening can start a process, and the user can send or stop a turn meanwhile.
      guard isReady(session) else {
        waiting.insert(session.id)
        return
      }

      taken = list.takeSends(for: session.id)
      let sends = taken.compactMap { send in vouchedName(send.applet).map { (name: $0, texts: send.texts) } }
      guard !sends.isEmpty else { return }

      try await live.send(AppletWatchList.prompt(sends), initiator: .dispatch)
    } catch {
      log.error("Applet sends to \(session.id, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")

      // A session that did not open still holds its sends.
      if taken.isEmpty { taken = list.takeSends(for: session.id) }

      for send in taken { runtime.loadedApplet(at: send.applet)?.print("sendToClaude(_:) failed: \(error.localizedDescription)") }
    }
  }
}

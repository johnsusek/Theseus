import Foundation
import TheseusCore

/// The agent's link to Theseus, whose File > New Theseus Applet, Add to Dock and Open Theseus Applet ask the agent to make, dock and open
/// applets, and whose Projects window lists how each one stands. Theseus connects when it runs; what happens to the applets goes back to
/// it as events, which are dropped while no Theseus is connected.
@MainActor
final class DockControl {
  private let host: DockHost
  /// The agent's executable as it was on disk when this process started, which tells Theseus whether an update replaced it since.
  private let launchedExecutable = ControlHello.stamp(ofExecutable: Bundle.main.executablePath ?? "")
  /// The Theseus that said hello.
  private var connection: NSXPCConnection?

  init(host: DockHost) { self.host = host }

  func post(_ event: ControlEvent) {
    guard let connection else { return }

    do {
      (connection.remoteObjectProxy as? AppletControlEventsProtocol)?.post(try event.message())
    } catch {
      log.error("An event for Theseus was not encoded: \(error.localizedDescription, privacy: .public)")
    }
  }

  // MARK: Theseus's connection

  /// Answers one of Theseus's calls. `hello` makes `connection` the Theseus that events go to.
  func answer(_ call: ControlCall, from connection: NSXPCConnection) async throws -> Data {
    switch call {
    case .hello:
      self.connection = connection
      return try JSONEncoder().encode(ControlHello(applets: host.statuses(), executable: launchedExecutable, isWorking: host.isWorking))
    case .make(let name):
      return try JSONEncoder().encode(try await conversations().make(named: name).path)
    case .open(let applet):
      return try JSONEncoder().encode(try await conversations().open(try DockHost.libraryFolder(of: applet)).path)
    case .dock(let applet, let transcript, let settings):
      return try JSONEncoder().encode(try await conversations().dock(try DockHost.libraryFolder(of: applet), forking: transcript.map { URL(filePath: $0) }, settings: settings).path)
    case .settle(let applet):
      return try JSONEncoder().encode(try await host.settle(applet, evenIfHeld: false))
    case .saveBatch(let applet, let changes):
      try await host.saveBatch(applet, changes)
    case .trash(let applet):
      try await host.trash(applet)
    case .registryChanged:
      host.registryChanged()
    }

    return Data()
  }

  private func conversations() throws -> any DockConversations {
    guard let conversations = host.conversations else { throw ToolFailure("The agent is starting.") }

    return conversations
  }

  /// Theseus quit or crashed.
  func left(_ connection: NSXPCConnection) {
    guard self.connection === connection else { return }

    self.connection = nil
  }
}

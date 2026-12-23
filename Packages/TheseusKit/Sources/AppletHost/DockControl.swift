import Foundation
import TheseusCore

/// The agent's link to Theseus, which shows each applet's Claude panel and runs its conversations. Theseus connects when it runs and asks
/// the host about the applets; what happens to them goes back as events. An event the person waits on starts Theseus hidden when it is
/// not running and is kept until Theseus says hello.
@MainActor
final class DockControl {
  private let host: DockHost
  /// The bundle the agent runs in.
  private let theseus: URL
  /// The agent's executable as it was on disk when this process started, which tells Theseus whether an update replaced it since.
  private let launchedExecutable = ControlHello.stamp(ofExecutable: Bundle.main.executablePath ?? "")
  /// The Theseus that said hello.
  private var connection: NSXPCConnection?
  private var waiting = WaitingEvents()
  private var startedTheseus: ContinuousClock.Instant?

  init(host: DockHost, theseus: URL) {
    self.host = host
    self.theseus = theseus
  }

  /// Tells Theseus what happened to an applet. With no Theseus connected the event is dropped, unless `startingTheseus`, which starts
  /// Theseus hidden and keeps the event for its hello.
  func post(_ event: ControlEvent, startingTheseus: Bool = false) {
    if let connection { return send(event, over: connection) }
    guard startingTheseus else { return }

    waiting.add(event)
    startTheseus()
  }

  private func send(_ event: ControlEvent, over connection: NSXPCConnection) {
    do {
      (connection.remoteObjectProxy as? AppletControlEventsProtocol)?.post(try event.message())
    } catch {
      log.error("An event for Theseus was not encoded: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// The Theseus this agent belongs to, hidden and in the background. When it has not said hello 15 seconds later, an applet whose
  /// person asked for Claude says so.
  private func startTheseus() {
    if let startedTheseus, startedTheseus.duration(to: .now) < .seconds(15) { return }

    let process = Process()

    startedTheseus = .now
    process.executableURL = URL(filePath: "/usr/bin/open")
    process.arguments = ["-g", "-j", theseus.path]

    do {
      try process.run()
      log.info("Started Theseus for an applet")
    } catch {
      log.error("Theseus not started for an applet: \(error.localizedDescription, privacy: .public)")
    }

    Task {
      do {
        try await Task.sleep(for: .seconds(15))
      } catch {
        return
      }

      guard connection == nil else { return }

      log.error("Theseus did not connect within 15 seconds of being started for an applet")

      for applet in waiting.askers { host.tellTheseusMissing(applet) }
    }
  }

  // MARK: Theseus's connection

  /// Answers one of Theseus's calls. `hello` makes `connection` the Theseus that events go to.
  func answer(_ call: ControlCall, from connection: NSXPCConnection) async throws -> Data {
    switch call {
    case .hello:
      self.connection = connection
      startedTheseus = nil
      return try JSONEncoder().encode(ControlHello(applets: host.statuses(), executable: launchedExecutable))
    case .hold(let applet, let held):
      try host.hold(applet, held)
    case .settle(let applet, let evenIfHeld):
      return try JSONEncoder().encode(try await host.settle(applet, evenIfHeld: evenIfHeld))
    case .act(let applet, let scene, let action):
      return try await host.act(applet, scene: scene, action: action)
    case .console(let applet):
      return try JSONEncoder().encode(try host.console(applet))
    case .loadReport(let applet):
      return try await host.loadReport(applet)
    case .saveBatch(let applet, let changes):
      try await host.saveBatch(applet, changes)
    case .commit(let applet, let message, let prompt):
      await host.commit(try host.applet(applet), message, prompt: prompt)
    case .restore(let applet, let prompts):
      try await host.restore(applet, before: prompts)
    case .importAttachment(let applet, let path):
      return try JSONEncoder().encode(try await host.importAttachment(applet, at: path))
    case .setIcon(let applet, let icns):
      try host.setIcon(applet, icns)
    case .setTriggerRunning(let applet, let running):
      try host.setTriggerRunning(applet, running)
    case .remove(let applet):
      await host.remove(applet)
    case .registryChanged:
      host.registryChanged()
    }

    return Data()
  }

  /// Sends what waited for Theseus, once its hello is answered.
  func deliverWaiting(to connection: NSXPCConnection) {
    guard self.connection === connection else { return }

    for event in waiting.take() { send(event, over: connection) }
  }

  /// Theseus quit or crashed, and with it every turn that held an applet's builds.
  func left(_ connection: NSXPCConnection) {
    guard self.connection === connection else { return }

    self.connection = nil
    host.releaseHolds()
  }
}

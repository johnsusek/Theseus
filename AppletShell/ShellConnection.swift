import AppKit

/// The shell's way to its host, Theseus's agent: it asks the agent for its applet's endpoint, connects there and says hello, after which
/// the agent builds the applet and loads it. A connection that drops after hello asks again, which reaches the agent launchd starts in
/// place of one that went. The agent refuses a process whose code hash is not the applet's bundle's, and then the applet says so and quits.
@MainActor
final class ShellConnection {
  static let shared = ShellConnection()

  private var rendezvous: NSXPCConnection?
  private var host: NSXPCConnection?
  private var quitting = false
  /// The connection the agent answered hello on; one that drops before then was refused.
  private var greeted: ObjectIdentifier?

  /// Logs a line through the agent, since nothing outside the sandbox can read the applet's own output.
  func note(_ line: String) {
    NSLog("%@", line)
    (rendezvous?.remoteObjectProxy as? AppletRendezvousProtocol)?.log(applet: ShellApplet.id, line: line)
  }

  func connect() {
    let rendezvous = self.rendezvous ?? NSXPCConnection(machServiceName: AppletRendezvousNames.shells)

    if self.rendezvous == nil {
      rendezvous.remoteObjectInterface = NSXPCInterface(with: AppletRendezvousProtocol.self)
      rendezvous.invalidationHandler = { Task { @MainActor in ShellConnection.shared.rendezvous = nil } }
      rendezvous.resume()
      self.rendezvous = rendezvous
    }

    let proxy = rendezvous.remoteObjectProxyWithErrorHandler { @Sendable error in
      Task { @MainActor in ShellConnection.shared.failed("The agent did not answer: \(error.localizedDescription)") }
    } as? AppletRendezvousProtocol

    proxy?.endpoint(applet: ShellApplet.id) { endpoint in
      Task { @MainActor in
        guard let endpoint else { return ShellConnection.shared.failed("The agent has no endpoint for \(ShellApplet.id).") }

        ShellConnection.shared.attach(endpoint)
      }
    }
  }

  private func attach(_ endpoint: NSXPCListenerEndpoint) {
    let connection = NSXPCConnection(listenerEndpoint: endpoint)
    let id = ObjectIdentifier(connection)

    connection.remoteObjectInterface = NSXPCInterface(with: AppletShellHostProtocol.self)
    connection.exportedInterface = NSXPCInterface(with: AppletShellProtocol.self)
    connection.exportedObject = ShellService()
    connection.invalidationHandler = { Task { @MainActor in ShellConnection.shared.lost(id) } }
    // A connection from an endpoint is only interrupted when the agent cancels the listener, which never takes it back.
    connection.interruptionHandler = { Task { @MainActor in ShellConnection.shared.lost(id) } }
    connection.resume()
    host = connection
    Runner.shared.resetGenerations()
    Runner.shared.host = connection

    let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable error in
      Task { @MainActor in
        ShellConnection.shared.note("Hello to the agent failed: \(error.localizedDescription)")
        ShellConnection.shared.lost(id)
      }
    } as? AppletShellHostProtocol

    proxy?.hello {
      Task { @MainActor in
        ShellConnection.shared.greeted = id
        ShellClaude.shared.reportActivation()
      }
    }
  }

  private func lost(_ id: ObjectIdentifier) {
    guard let host, ObjectIdentifier(host) == id, !quitting else { return }

    self.host = nil
    Runner.shared.host = nil

    guard greeted == id else { return failed("The agent did not accept this applet's connection.") }

    note("Lost the agent; asking again")
    connect()
  }

  /// Sends the agent a message once it accepted the connection; before that, and while reconnecting, the message is dropped.
  func tell(_ send: (AppletShellHostProtocol) -> Void) {
    guard let host, greeted == ObjectIdentifier(host), let proxy = host.remoteObjectProxyWithErrorHandler({ @Sendable error in
      Task { @MainActor in ShellConnection.shared.note("A message to the agent failed: \(error.localizedDescription)") }
    }) as? AppletShellHostProtocol else { return }

    send(proxy)
  }

  /// The applet is going to the Trash, so it quits once the reply is on its way.
  func quit() {
    quitting = true
    DispatchQueue.main.async { NSApp.terminate(nil) }
  }

  private func failed(_ reason: String) {
    guard !quitting else { return }

    quitting = true
    note(reason)
    NSApp.activate()

    let alert = NSAlert()

    alert.messageText = String(localized: .Shell.noTheseus(name: ShellApplet.name))
    alert.informativeText = String(localized: .Shell.noTheseusDetail)
    alert.addButton(withTitle: String(localized: .Shell.noTheseusQuit))
    alert.runModal()
    NSApp.terminate(nil)
  }
}

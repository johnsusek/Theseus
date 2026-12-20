import AppKit

/// The shell's way to Theseus: it asks the agent for its app's endpoint, connects there and says hello, after which Theseus builds the
/// app and loads it. A connection that drops after hello asks the agent again, which starts Theseus when it is gone. Theseus refuses a
/// process whose code hash is not the app's bundle's, and then the app says so and quits.
@MainActor
final class ShellConnection {
  static let shared = ShellConnection()

  private var rendezvous: NSXPCConnection?
  private var host: NSXPCConnection?
  private var quitting = false
  /// The connection Theseus answered hello on; one that drops before then was refused.
  private var greeted: ObjectIdentifier?

  /// Logs a line through the agent, since nothing outside the sandbox can read the app's own output.
  func note(_ line: String) {
    NSLog("%@", line)
    (rendezvous?.remoteObjectProxy as? AppRendezvousProtocol)?.log(app: ShellApp.id, line: line)
  }

  func connect() {
    let rendezvous = self.rendezvous ?? NSXPCConnection(machServiceName: AppRendezvousNames.shells)

    if self.rendezvous == nil {
      rendezvous.remoteObjectInterface = NSXPCInterface(with: AppRendezvousProtocol.self)
      rendezvous.invalidationHandler = { Task { @MainActor in ShellConnection.shared.rendezvous = nil } }
      rendezvous.resume()
      self.rendezvous = rendezvous
    }

    let proxy = rendezvous.remoteObjectProxyWithErrorHandler { error in
      Task { @MainActor in ShellConnection.shared.failed("The agent did not answer: \(error.localizedDescription)") }
    } as? AppRendezvousProtocol

    proxy?.endpoint(app: ShellApp.id) { endpoint in
      Task { @MainActor in
        guard let endpoint else { return ShellConnection.shared.failed("The agent has no endpoint for \(ShellApp.id).") }

        ShellConnection.shared.attach(endpoint)
      }
    }
  }

  private func attach(_ endpoint: NSXPCListenerEndpoint) {
    let connection = NSXPCConnection(listenerEndpoint: endpoint)
    let id = ObjectIdentifier(connection)

    connection.remoteObjectInterface = NSXPCInterface(with: AppShellHostProtocol.self)
    connection.exportedInterface = NSXPCInterface(with: AppShellProtocol.self)
    connection.exportedObject = ShellService()
    connection.invalidationHandler = { Task { @MainActor in ShellConnection.shared.lost(id) } }
    // A connection from an endpoint is only interrupted when Theseus cancels the listener, which never takes it back.
    connection.interruptionHandler = { Task { @MainActor in ShellConnection.shared.lost(id) } }
    connection.resume()
    host = connection
    Runner.shared.resetGenerations()
    Runner.shared.host = connection

    let proxy = connection.remoteObjectProxyWithErrorHandler { error in
      Task { @MainActor in
        ShellConnection.shared.note("Hello to Theseus failed: \(error.localizedDescription)")
        ShellConnection.shared.lost(id)
      }
    } as? AppShellHostProtocol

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

    guard greeted == id else { return failed("Theseus did not accept this app's connection.") }

    note("Lost Theseus; asking the agent again")
    connect()
  }

  /// Sends Theseus a message once it accepted the connection; before that, and while reconnecting, the message is dropped.
  func tell(_ send: (AppShellHostProtocol) -> Void) {
    guard let host, greeted == ObjectIdentifier(host), let proxy = host.remoteObjectProxyWithErrorHandler({ error in
      Task { @MainActor in ShellConnection.shared.note("A message to Theseus failed: \(error.localizedDescription)") }
    }) as? AppShellHostProtocol else { return }

    send(proxy)
  }

  /// Theseus is quitting, so the app quits once the reply is on its way.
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

    alert.messageText = String(localized: .Shell.noTheseus(name: ShellApp.name))
    alert.informativeText = String(localized: .Shell.noTheseusDetail)
    alert.addButton(withTitle: String(localized: .Shell.noTheseusQuit))
    alert.runModal()
    NSApp.terminate(nil)
  }
}

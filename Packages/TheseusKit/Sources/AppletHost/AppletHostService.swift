import Foundation
import TheseusCore

/// The agent's two Mach services for the applets in the Dock: the one their shells ask for a listener, and the one Theseus asks about
/// them. Shells may be any process, since each listener checks the code hash of what connects to it; only Theseus's own signature
/// reaches the second.
@MainActor
public final class AppletHostService {
  private let host: DockHost
  private let shells = NSXPCListener(machServiceName: AppletRendezvousNames.shells)
  private let theseus = NSXPCListener(machServiceName: AppletRendezvousNames.control)
  private let shellsDelegate: ShellsDelegate
  private let theseusDelegate: TheseusDelegate

  /// `theseus` is the bundle the agent runs in.
  public init(theseus: URL) {
    let control: DockControl

    host = DockHost(theseus: theseus)
    control = DockControl(host: host, theseus: theseus)
    host.control = control
    shellsDelegate = ShellsDelegate(host: host)
    theseusDelegate = TheseusDelegate(control: control)
  }

  public func start() {
    shells.delegate = shellsDelegate
    theseus.delegate = theseusDelegate
    theseus.setConnectionCodeSigningRequirement(AppletRendezvousNames.controlRequirement)
    shells.resume()
    theseus.resume()
    host.start()
  }
}

private final class ShellsDelegate: NSObject, NSXPCListenerDelegate, Sendable {
  private let host: DockHost

  init(host: DockHost) { self.host = host }

  func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
    connection.exportedInterface = NSXPCInterface(with: AppletRendezvousProtocol.self)
    connection.exportedObject = ShellSide(host: host, pid: connection.processIdentifier)
    connection.resume()
    return true
  }
}

/// Holds the control, which nothing else does.
private final class TheseusDelegate: NSObject, NSXPCListenerDelegate, Sendable {
  private let control: DockControl

  init(control: DockControl) { self.control = control }

  func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
    nonisolated(unsafe) let accepted = connection

    connection.exportedInterface = NSXPCInterface(with: AppletControlProtocol.self)
    connection.remoteObjectInterface = NSXPCInterface(with: AppletControlEventsProtocol.self)
    connection.exportedObject = ControlSide(control: control, connection: connection)
    connection.invalidationHandler = { [control] in Task { @MainActor in control.left(accepted) } }
    connection.resume()
    return true
  }
}

/// A shell's calls from before it reaches its applet's listener.
private final class ShellSide: NSObject, AppletRendezvousProtocol, Sendable {
  private let host: DockHost
  private let pid: pid_t

  init(host: DockHost, pid: pid_t) {
    self.host = host
    self.pid = pid
  }

  func endpoint(applet: String, reply: @escaping @Sendable (NSXPCListenerEndpoint?) -> Void) {
    Task { @MainActor in reply(host.endpoint(for: applet)) }
  }

  func log(applet: String, line: String) {
    AppletHost.log.info("Applet \(applet.prefix(64), privacy: .public) pid \(self.pid): \(line.prefix(2000), privacy: .public)")
  }
}

/// Theseus's calls, each answered on the main actor. A call that does not decode is refused.
private final class ControlSide: NSObject, AppletControlProtocol, Sendable {
  private let control: DockControl
  private nonisolated(unsafe) weak var connection: NSXPCConnection?

  init(control: DockControl, connection: NSXPCConnection) {
    self.control = control
    self.connection = connection
  }

  func send(_ call: Data, reply: @escaping @Sendable (Data?, String?) -> Void) {
    nonisolated(unsafe) let connection = connection

    Task { @MainActor in
      guard let connection else { return reply(nil, "Theseus's connection closed.") }

      do {
        let decoded = try ControlCall(message: call)

        reply(try await control.answer(decoded, from: connection), nil)

        if case .hello = decoded { control.deliverWaiting(to: connection) }
      } catch {
        reply(nil, error.localizedDescription)
      }
    }
  }
}

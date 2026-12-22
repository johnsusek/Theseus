import Foundation

/// The agent's two Mach services that bring an applet's shell and Theseus together.
enum AppletRendezvousNames {
  /// Shells ask it for their applet's endpoint.
  static let shells = "net.johnsolo.Theseus.applets"
  /// Theseus hands it the endpoints; only Theseus's own signature may connect.
  static let hosts = "net.johnsolo.Theseus.applets.host"
  static let hostRequirement = "identifier \"net.johnsolo.Theseus\" and anchor apple generic and certificate leaf[subject.OU] = \"WX2UGCD2SK\""
}

/// What a shell asks the agent.
@objc(AppletRendezvousProtocol)
protocol AppletRendezvousProtocol {
  /// The endpoint of the applet's listener in Theseus, starting Theseus hidden when it is not running. Nil after 15 seconds without one.
  func endpoint(applet: String, reply: @escaping @Sendable (NSXPCListenerEndpoint?) -> Void)
  /// A shell's line from before it reaches Theseus, which the agent logs.
  func log(applet: String, line: String)
}

/// What Theseus tells the agent.
@objc(AppletRendezvousHostProtocol)
protocol AppletRendezvousHostProtocol {
  func register(applet: String, endpoint: NSXPCListenerEndpoint)
  func unregister(applet: String)
}

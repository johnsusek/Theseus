import Foundation

/// The agent's two Mach services for applets in the Dock, which it hosts.
package enum AppletRendezvousNames {
  /// Shells ask it for their applet's endpoint.
  package static let shells = "net.johnsolo.Theseus.applets"
  /// Theseus asks the agent about the applets it hosts and hears from them there; only Theseus's own signature may connect.
  package static let control = "net.johnsolo.Theseus.applets.host"
  package static let controlRequirement = "identifier \"net.johnsolo.Theseus\" and anchor apple generic and certificate leaf[subject.OU] = \"WX2UGCD2SK\""
}

/// What a shell asks the agent.
@objc(AppletRendezvousProtocol)
package protocol AppletRendezvousProtocol {
  /// The endpoint of the applet's listener in the agent, which only the applet's bundle may connect to. Nil for an id that names no applet
  /// in the Dock.
  func endpoint(applet: String, reply: @escaping @Sendable (NSXPCListenerEndpoint?) -> Void)
  /// A shell's line from before it reaches its listener, which the agent logs.
  func log(applet: String, line: String)
}

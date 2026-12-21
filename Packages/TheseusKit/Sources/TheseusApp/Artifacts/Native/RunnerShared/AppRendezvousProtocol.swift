import Foundation

/// The agent's two Mach services that bring an app's shell and Theseus together.
enum AppRendezvousNames {
  /// Shells ask it for their app's endpoint.
  static let shells = "net.johnsolo.Theseus.apps"
  /// Theseus hands it the endpoints; only Theseus's own signature may connect.
  static let hosts = "net.johnsolo.Theseus.apps.host"
  static let hostRequirement = "identifier \"net.johnsolo.Theseus\" and anchor apple generic and certificate leaf[subject.OU] = \"WX2UGCD2SK\""
}

/// What a shell asks the agent.
@objc(AppRendezvousProtocol)
protocol AppRendezvousProtocol {
  /// The endpoint of the app's listener in Theseus, starting Theseus hidden when it is not running. Nil after 15 seconds without one.
  func endpoint(app: String, reply: @escaping @Sendable (NSXPCListenerEndpoint?) -> Void)
  /// A shell's line from before it reaches Theseus, which the agent logs.
  func log(app: String, line: String)
}

/// What Theseus tells the agent.
@objc(AppRendezvousHostProtocol)
protocol AppRendezvousHostProtocol {
  func register(app: String, endpoint: NSXPCListenerEndpoint)
  func unregister(app: String)
}

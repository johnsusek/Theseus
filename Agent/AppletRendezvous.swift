import Foundation

/// Brings an applet's shell to Theseus: Theseus registers one listener endpoint per applet, and a shell asks for its applet's. A shell that asks
/// while no Theseus is connected starts Theseus hidden and waits up to 15 seconds for the endpoint.
final class AppletRendezvous: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
  private let lock = NSLock()
  /// Each applet's endpoint and the Theseus connection that registered it.
  private var endpoints: [String: (endpoint: NSXPCListenerEndpoint, host: ObjectIdentifier)] = [:]
  private var hosts: Set<ObjectIdentifier> = []
  private var waiting: [String: [UUID: @Sendable (NSXPCListenerEndpoint?) -> Void]] = [:]
  private var launched = Date.distantPast
  private let shells = NSXPCListener(machServiceName: AppletRendezvousNames.shells)
  private let theseus = NSXPCListener(machServiceName: AppletRendezvousNames.hosts)

  func start() {
    shells.delegate = self
    theseus.delegate = self
    theseus.setConnectionCodeSigningRequirement(AppletRendezvousNames.hostRequirement)
    shells.resume()
    theseus.resume()
  }

  func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
    let id = ObjectIdentifier(connection)

    if listener === theseus {
      connection.exportedInterface = NSXPCInterface(with: AppletRendezvousHostProtocol.self)
      connection.exportedObject = HostSide(rendezvous: self, host: id)
      connection.invalidationHandler = { [weak self] in self?.hostLeft(id) }
      _ = locked { hosts.insert(id) }
    } else {
      connection.exportedInterface = NSXPCInterface(with: AppletRendezvousProtocol.self)
      connection.exportedObject = ShellSide(rendezvous: self, pid: connection.processIdentifier)
    }

    connection.resume()
    return true
  }

  fileprivate func register(_ applet: String, _ endpoint: NSXPCListenerEndpoint, host: ObjectIdentifier) {
    let pending = locked {
      endpoints[applet] = (endpoint, host)
      return waiting.removeValue(forKey: applet) ?? [:]
    }

    log.info("Applet \(applet, privacy: .public) registered, \(pending.count) waiting")

    for reply in pending.values { reply(endpoint) }
  }

  fileprivate func unregister(_ applet: String, host: ObjectIdentifier) {
    locked { if endpoints[applet]?.host == host { endpoints[applet] = nil } }
  }

  /// Theseus quit or crashed, so its endpoints lead nowhere.
  private func hostLeft(_ host: ObjectIdentifier) {
    locked {
      hosts.remove(host)
      endpoints = endpoints.filter { $0.value.host != host }
    }
  }

  fileprivate func endpoint(_ applet: String, reply: @escaping @Sendable (NSXPCListenerEndpoint?) -> Void) {
    let id = UUID()
    let (found, launch) = locked { () -> (NSXPCListenerEndpoint?, Bool) in
      if let found = endpoints[applet]?.endpoint { return (found, false) }

      waiting[applet, default: [:]][id] = reply
      let launch = hosts.isEmpty && launched.timeIntervalSinceNow < -15

      if launch { launched = .now }

      return (nil, launch)
    }

    if let found { return reply(found) }

    if launch { launchTheseus() }

    DispatchQueue.global().asyncAfter(deadline: .now() + 15) { [weak self] in
      guard let self, let late = locked({ waiting[applet]?.removeValue(forKey: id) }) else { return }

      log.error("No Theseus endpoint for applet \(applet, privacy: .public) after 15 seconds")
      late(nil)
    }
  }

  /// The Theseus this agent belongs to, hidden and in the background.
  private func launchTheseus() {
    let process = Process()

    process.executableURL = URL(filePath: "/usr/bin/open")
    process.arguments = ["-g", "-j", Bundle.main.bundleURL.path]

    do {
      try process.run()
      log.info("Started Theseus for an applet")
    } catch {
      log.error("Theseus not started for an applet: \(error.localizedDescription, privacy: .public)")
    }
  }

  private func locked<Result>(_ work: () -> Result) -> Result {
    lock.lock()
    defer { lock.unlock() }

    return work()
  }
}

/// Theseus's calls, tagged with its connection so a later Theseus's endpoints are never dropped for an earlier one's exit.
private final class HostSide: NSObject, AppletRendezvousHostProtocol {
  private weak var rendezvous: AppletRendezvous?
  private let host: ObjectIdentifier

  init(rendezvous: AppletRendezvous, host: ObjectIdentifier) {
    self.rendezvous = rendezvous
    self.host = host
  }

  func register(applet: String, endpoint: NSXPCListenerEndpoint) { rendezvous?.register(applet, endpoint, host: host) }

  func unregister(applet: String) { rendezvous?.unregister(applet, host: host) }
}

private let shellLog = log

private final class ShellSide: NSObject, AppletRendezvousProtocol {
  private weak var rendezvous: AppletRendezvous?
  private let pid: pid_t

  init(rendezvous: AppletRendezvous, pid: pid_t) {
    self.rendezvous = rendezvous
    self.pid = pid
  }

  func endpoint(applet: String, reply: @escaping @Sendable (NSXPCListenerEndpoint?) -> Void) {
    guard applet.utf8.count <= 64 else { return reply(nil) }

    rendezvous?.endpoint(applet, reply: reply)
  }

  func log(applet: String, line: String) { shellLog.info("Applet \(applet.prefix(64), privacy: .public) pid \(self.pid): \(line.prefix(2000), privacy: .public)") }
}

import Foundation

/// Brings an app's shell to Theseus: Theseus registers one listener endpoint per app, and a shell asks for its app's. A shell that asks
/// while no Theseus is connected starts Theseus hidden and waits up to 15 seconds for the endpoint.
final class AppRendezvous: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
  private let lock = NSLock()
  /// Each app's endpoint and the Theseus connection that registered it.
  private var endpoints: [String: (endpoint: NSXPCListenerEndpoint, host: ObjectIdentifier)] = [:]
  private var hosts: Set<ObjectIdentifier> = []
  private var waiting: [String: [UUID: @Sendable (NSXPCListenerEndpoint?) -> Void]] = [:]
  private var launched = Date.distantPast
  private let shells = NSXPCListener(machServiceName: AppRendezvousNames.shells)
  private let theseus = NSXPCListener(machServiceName: AppRendezvousNames.hosts)

  func start() {
    shells.delegate = self
    theseus.delegate = self
    theseus.setConnectionCodeSigningRequirement(AppRendezvousNames.hostRequirement)
    shells.resume()
    theseus.resume()
  }

  func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
    let id = ObjectIdentifier(connection)

    if listener === theseus {
      connection.exportedInterface = NSXPCInterface(with: AppRendezvousHostProtocol.self)
      connection.exportedObject = HostSide(rendezvous: self, host: id)
      connection.invalidationHandler = { [weak self] in self?.hostLeft(id) }
      _ = locked { hosts.insert(id) }
    } else {
      connection.exportedInterface = NSXPCInterface(with: AppRendezvousProtocol.self)
      connection.exportedObject = ShellSide(rendezvous: self, pid: connection.processIdentifier)
    }

    connection.resume()
    return true
  }

  fileprivate func register(_ app: String, _ endpoint: NSXPCListenerEndpoint, host: ObjectIdentifier) {
    let pending = locked {
      endpoints[app] = (endpoint, host)
      return waiting.removeValue(forKey: app) ?? [:]
    }

    log.info("App \(app, privacy: .public) registered, \(pending.count) waiting")

    for reply in pending.values { reply(endpoint) }
  }

  fileprivate func unregister(_ app: String, host: ObjectIdentifier) {
    locked { if endpoints[app]?.host == host { endpoints[app] = nil } }
  }

  /// Theseus quit or crashed, so its endpoints lead nowhere.
  private func hostLeft(_ host: ObjectIdentifier) {
    locked {
      hosts.remove(host)
      endpoints = endpoints.filter { $0.value.host != host }
    }
  }

  fileprivate func endpoint(_ app: String, reply: @escaping @Sendable (NSXPCListenerEndpoint?) -> Void) {
    let id = UUID()
    let (found, launch) = locked { () -> (NSXPCListenerEndpoint?, Bool) in
      if let found = endpoints[app]?.endpoint { return (found, false) }

      waiting[app, default: [:]][id] = reply
      let launch = hosts.isEmpty && launched.timeIntervalSinceNow < -15

      if launch { launched = .now }

      return (nil, launch)
    }

    if let found { return reply(found) }

    if launch { launchTheseus() }

    DispatchQueue.global().asyncAfter(deadline: .now() + 15) { [weak self] in
      guard let self, let late = locked({ waiting[app]?.removeValue(forKey: id) }) else { return }

      log.error("No Theseus endpoint for app \(app, privacy: .public) after 15 seconds")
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
      log.info("Started Theseus for an app")
    } catch {
      log.error("Theseus not started for an app: \(error.localizedDescription, privacy: .public)")
    }
  }

  private func locked<Result>(_ work: () -> Result) -> Result {
    lock.lock()
    defer { lock.unlock() }

    return work()
  }
}

/// Theseus's calls, tagged with its connection so a later Theseus's endpoints are never dropped for an earlier one's exit.
private final class HostSide: NSObject, AppRendezvousHostProtocol {
  private weak var rendezvous: AppRendezvous?
  private let host: ObjectIdentifier

  init(rendezvous: AppRendezvous, host: ObjectIdentifier) {
    self.rendezvous = rendezvous
    self.host = host
  }

  func register(app: String, endpoint: NSXPCListenerEndpoint) { rendezvous?.register(app, endpoint, host: host) }

  func unregister(app: String) { rendezvous?.unregister(app, host: host) }
}

private let shellLog = log

private final class ShellSide: NSObject, AppRendezvousProtocol {
  private weak var rendezvous: AppRendezvous?
  private let pid: pid_t

  init(rendezvous: AppRendezvous, pid: pid_t) {
    self.rendezvous = rendezvous
    self.pid = pid
  }

  func endpoint(app: String, reply: @escaping @Sendable (NSXPCListenerEndpoint?) -> Void) {
    guard app.utf8.count <= 64 else { return reply(nil) }

    rendezvous?.endpoint(app, reply: reply)
  }

  func log(app: String, line: String) { shellLog.info("App \(app.prefix(64), privacy: .public) pid \(self.pid): \(line.prefix(2000), privacy: .public)") }
}

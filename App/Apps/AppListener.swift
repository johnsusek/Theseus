import Foundation
import Synchronization

/// One app's anonymous listener. Only a process whose code hash is the app's bundle's can connect, and every connection it takes is
/// that app's. Each connection gets a number past the pool's slots, which what it sends is filed under.
final class AppListener: NSObject, NSXPCListenerDelegate, Sendable {
  struct Events: Sendable {
    let calls: RunnerHostCalls
    let accepted: @MainActor @Sendable (_ slot: Int, _ connection: NSXPCConnection) -> Void
    let greeted: @MainActor @Sendable (_ slot: Int) -> Void
    let ended: @MainActor @Sendable (_ slot: Int) -> Void
    let isCurrent: @MainActor @Sendable (_ slot: Int) -> Bool
    let shell: @MainActor @Sendable (_ slot: Int, _ event: ShellEvent) -> Void
  }

  /// What a shell reports of its app beyond a runner's messages.
  enum ShellEvent: Sendable {
    case activation(active: Bool, frame: NSRect)
    case showPanel(frame: NSRect)
    case fixBuild
  }

  private static let nextSlot = Mutex(1_000)

  let codeHash: String
  nonisolated(unsafe) let listener = NSXPCListener.anonymous()
  private let events: Events

  init(codeHash: String, events: Events) {
    self.codeHash = codeHash
    self.events = events
    super.init()
    listener.setConnectionCodeSigningRequirement("cdhash H\"\(codeHash)\"")
    listener.delegate = self
    listener.resume()
  }

  func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
    let slot = Self.nextSlot.withLock { slot in
      slot += 1
      return slot
    }
    let events = events

    connection.exportedInterface = NSXPCInterface(with: AppShellHostProtocol.self)
    connection.remoteObjectInterface = NSXPCInterface(with: AppShellProtocol.self)
    connection.exportedObject = AppShellHost(slot: slot, host: events.calls, current: { events.isCurrent(slot) }, greeted: { events.greeted(slot) }, shell: { events.shell(slot, $0) }) {
      events.calls.log(slot, "The app stopped because it exceeded the host message limits.")
      events.ended(slot)
    }
    connection.invalidationHandler = { DispatchQueue.main.async { MainActor.assumeIsolated { events.ended(slot) } } }

    // The main queue runs these in order, so the runner exists before the hello that the connection's first message carries.
    nonisolated(unsafe) let accepted = connection
    DispatchQueue.main.async { MainActor.assumeIsolated { events.accepted(slot, accepted) } }
    connection.resume()
    return true
  }
}

/// What an app's process sends: a runner's messages, its hello and its reports for the Claude panel.
final class AppShellHost: RunnerHost, AppShellHostProtocol {
  private let greeted: @MainActor @Sendable () -> Void
  private let shell: @MainActor @Sendable (AppListener.ShellEvent) -> Void
  private let isCurrent: @MainActor @Sendable () -> Bool

  init(slot: Int, host: RunnerHostCalls, current: @escaping @MainActor @Sendable () -> Bool, greeted: @escaping @MainActor @Sendable () -> Void, shell: @escaping @MainActor @Sendable (AppListener.ShellEvent) -> Void, overloaded: @escaping @MainActor @Sendable () -> Void) {
    self.greeted = greeted
    self.shell = shell
    isCurrent = current
    super.init(slot: slot, host: host, current: current, overloaded: overloaded)
  }

  func activation(active: Bool, frame: NSRect) { report(.activation(active: active, frame: frame)) }

  func showPanel(frame: NSRect) { report(.showPanel(frame: frame)) }

  func fixBuild() { report(.fixBuild) }

  private func report(_ event: AppListener.ShellEvent) {
    DispatchQueue.main.async { [shell, isCurrent] in
      MainActor.assumeIsolated {
        guard isCurrent() else { return }

        shell(event)
      }
    }
  }

  func hello(reply: @escaping @Sendable () -> Void) {
    DispatchQueue.main.async { [greeted] in
      MainActor.assumeIsolated { greeted() }
      reply()
    }
  }
}

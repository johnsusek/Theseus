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
    /// A file dropped on the app's window: copies it into the app's attachments and returns the encoded attachment.
    let imported: @MainActor @Sendable (_ slot: Int, _ name: String, _ handle: FileHandle) async throws -> Data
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
    connection.exportedObject = AppShellHost(slot: slot, host: events.calls, current: { events.isCurrent(slot) }, greeted: { events.greeted(slot) }, imported: { name, handle in try await events.imported(slot, name, handle) }) {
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

/// What an app's process sends: a runner's messages, its hello and the files dropped on its windows.
final class AppShellHost: RunnerHost, AppShellHostProtocol {
  private let greeted: @MainActor @Sendable () -> Void
  private let current: @MainActor @Sendable () -> Bool
  private let imported: @MainActor @Sendable (_ name: String, _ handle: FileHandle) async throws -> Data
  private let importing = ImportGate()

  init(slot: Int, host: RunnerHostCalls, current: @escaping @MainActor @Sendable () -> Bool, greeted: @escaping @MainActor @Sendable () -> Void, imported: @escaping @MainActor @Sendable (_ name: String, _ handle: FileHandle) async throws -> Data, overloaded: @escaping @MainActor @Sendable () -> Void) {
    self.greeted = greeted
    self.current = current
    self.imported = imported
    super.init(slot: slot, host: host, current: current, overloaded: overloaded)
  }

  /// The shell sends a drop's files one at a time, so a second import while one runs is refused.
  func importAttachment(name: String, handle: FileHandle, reply: @escaping @Sendable (Data?, String?) -> Void) {
    guard name.utf8.count <= 1_024 else { return reply(nil, "The file's name is too long.") }
    guard importing.enter() else { return reply(nil, "Another file is being added.") }

    Task { @MainActor [current, imported, importing] in
      defer { importing.leave() }
      guard current() else { return reply(nil, "The app is not connected.") }

      do {
        reply(try await imported(name, handle), nil)
      } catch {
        reply(nil, error.localizedDescription)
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

/// Lets one import run at a time for an app's process.
private final class ImportGate: Sendable {
  private let busy = Mutex(false)

  func enter() -> Bool {
    busy.withLock { busy in
      defer { busy = true }
      return !busy
    }
  }

  func leave() { busy.withLock { $0 = false } }
}

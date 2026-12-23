import Foundation
import Synchronization
import TheseusCore

/// One applet's anonymous listener in the agent. Only a process whose code hash is the applet's bundle's can connect, and every
/// connection it takes is that applet's. Each connection gets a number, which what it sends is filed under.
final class AppletListener: NSObject, NSXPCListenerDelegate, Sendable {
  struct Events: Sendable {
    let calls: RunnerHostCalls
    let accepted: @MainActor @Sendable (_ slot: Int, _ connection: NSXPCConnection) -> Void
    let greeted: @MainActor @Sendable (_ slot: Int) -> Void
    let ended: @MainActor @Sendable (_ slot: Int) -> Void
    let isCurrent: @MainActor @Sendable (_ slot: Int) -> Bool
    let shell: @MainActor @Sendable (_ slot: Int, _ event: ShellEvent) -> Void
    /// A file dropped on the applet's window: copies it into the applet's attachments and returns the encoded attachment.
    let imported: @MainActor @Sendable (_ slot: Int, _ name: String, _ handle: FileHandle) async throws -> Data
  }

  /// What a shell reports of its applet beyond a runner's messages.
  enum ShellEvent: Sendable {
    case activation(active: Bool, frame: NSRect)
    case showPanel(frame: NSRect)
    case fixBuild
    /// File > Revert To, by the version's id.
    case revert(String)
    /// File > Triggers, by the trigger file's path.
    case chooseTrigger(String)
  }

  private static let nextSlot = Mutex(0)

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

    connection.exportedInterface = NSXPCInterface(with: AppletShellHostProtocol.self)
    connection.remoteObjectInterface = NSXPCInterface(with: AppletShellProtocol.self)
    connection.exportedObject = AppletShellHost(slot: slot, host: events.calls, current: { events.isCurrent(slot) }, greeted: { events.greeted(slot) }, shell: { events.shell(slot, $0) }, imported: { name, handle in try await events.imported(slot, name, handle) }) {
      events.calls.log(slot, "The applet stopped because it exceeded the host message limits.")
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

/// What an applet's process sends: a runner's messages, its hello, its reports for the Claude panel and the files dropped on its windows.
/// Its own calls count against a gate of their own, with the limits a runner's messages have.
final class AppletShellHost: NSObject, AppletShellHostProtocol {
  /// Takes the messages every runner sends, and gates the shell's own calls.
  private let runner: RunnerHost
  private let greeted: @MainActor @Sendable () -> Void
  private let shell: @MainActor @Sendable (AppletListener.ShellEvent) -> Void
  private let imported: @MainActor @Sendable (_ name: String, _ handle: FileHandle) async throws -> Data

  init(slot: Int, host: RunnerHostCalls, current: @escaping @MainActor @Sendable () -> Bool, greeted: @escaping @MainActor @Sendable () -> Void, shell: @escaping @MainActor @Sendable (AppletListener.ShellEvent) -> Void, imported: @escaping @MainActor @Sendable (_ name: String, _ handle: FileHandle) async throws -> Data, overloaded: @escaping @MainActor @Sendable () -> Void) {
    runner = RunnerHost(slot: slot, host: host, current: current, overloaded: overloaded)
    self.greeted = greeted
    self.shell = shell
    self.imported = imported
  }

  func send(_ call: Data, reply: @escaping @Sendable (Data?, String?) -> Void) { runner.send(call, reply: reply) }

  func post(_ call: Data) { runner.post(call) }

  func activation(active: Bool, frame: NSRect) { runner.run(true) { [shell] in shell(.activation(active: active, frame: frame)) } }

  func showPanel(frame: NSRect) { runner.run(true) { [shell] in shell(.showPanel(frame: frame)) } }

  func fixBuild() { runner.run(true) { [shell] in shell(.fixBuild) } }

  /// The agent acts only on an id it listed, so a longer one is refused here.
  func revert(to version: String) { runner.run(version.utf8.count <= 64) { [shell] in shell(.revert(version)) } }

  func chooseTrigger(_ trigger: String) { runner.run(trigger.utf8.count <= 4_096) { [shell] in shell(.chooseTrigger(trigger)) } }

  /// The shell sends a drop's files one at a time, so a second import while one runs is refused.
  func importAttachment(name: String, handle: FileHandle, reply: @escaping @Sendable (Data?, String?) -> Void) {
    let fits = name.utf8.count <= 1_024
    let disconnected = "The applet is not connected."
    let taken = runner.run(fits, alone: true, stopped: { reply(nil, disconnected) }) { [imported] in
      do {
        reply(try await imported(name, handle), nil)
      } catch {
        reply(nil, error.localizedDescription)
      }
    }

    switch taken {
    case .runs: return
    case .busy: reply(nil, "Another file is being added.")
    case .stopped: reply(nil, disconnected)
    case .overLimits: reply(nil, fits ? "The applet exceeded its runner request limits." : "The file's name is too long.")
    }
  }

  /// The shell waits for the reply, so it comes whether or not the call is taken.
  func hello(reply: @escaping @Sendable () -> Void) {
    let taken = runner.run(true, stopped: reply) { [greeted] in
      greeted()
      reply()
    }

    if taken != .runs { reply() }
  }
}

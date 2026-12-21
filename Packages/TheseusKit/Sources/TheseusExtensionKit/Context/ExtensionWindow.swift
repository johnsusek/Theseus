import Foundation
import Observation
#if SWIFT_PACKAGE
import TheseusCore
#endif

/// One Theseus window as the runner mirrors it, shared by every extension's context in that window. Theseus sends a new snapshot
/// whenever the window's project, conversations or shown conversation change.
@_spi(Host)
@MainActor @Observable
public final class ExtensionWindow {
  public private(set) var snapshot: WindowSnapshot?
  @ObservationIgnored private var listeners: [UUID: AsyncStream<TheseusEvent>.Continuation] = [:]

  public nonisolated init() {}

  /// Takes a new snapshot and tells listeners what it changed against the one before.
  public func update(_ new: WindowSnapshot) {
    guard new != snapshot else { return }

    let old = snapshot
    snapshot = new
    guard let old else { return }

    let before = Dictionary(old.conversations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let after = Dictionary(new.conversations.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })

    if before.mapValues(\.title) != after { yield(.conversationsChanged) }

    for conversation in new.conversations where before[conversation.id]?.isRunning == true && !conversation.isRunning {
      yield(.turnFinished(conversation: conversation.id))
    }
  }

  /// The window closed, so its event streams end.
  public func close() {
    for listener in listeners.values { listener.finish() }

    listeners = [:]
  }

  func events() -> AsyncStream<TheseusEvent> {
    let id = UUID()
    let (stream, continuation) = AsyncStream.makeStream(of: TheseusEvent.self)

    listeners[id] = continuation
    continuation.onTermination = { [weak self] _ in Task { @MainActor in self?.listeners[id] = nil } }
    return stream
  }

  private func yield(_ event: TheseusEvent) {
    for listener in listeners.values { listener.yield(event) }
  }
}

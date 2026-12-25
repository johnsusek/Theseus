import ExtensionFoundation
import Foundation
import TheseusCore

/// The sixteen runners bundled in Theseus, each running at most one applet at a time, so applets never share a process. Slots 1 to 8
/// have no network and run applets without the internet capability; 9 to 16 run those with it. When every runner of a kind is taken,
/// an idle applet of that kind can give up its runner. A runner that fails to start is left out until Theseus quits.
@MainActor
final class RunnerPool {
  let runners: [PoolRunner]
  /// The applet folder each busy slot runs.
  private var held: [Int: URL] = [:]
  private(set) var failed: Set<Int> = []

  /// Whether every runner of the kind `online` names failed to start.
  func allFailed(online: Bool) -> Bool { runners.filter { Self.isOnline($0.slot) == online }.allSatisfy { failed.contains($0.slot) } }

  init(calls: RunnerHostCalls) { runners = (1...16).map { PoolRunner(slot: $0, host: calls) } }

  /// Whether the slot's runner has the network, for applets with the internet capability.
  static func isOnline(_ slot: Int) -> Bool { slot > 8 }

  func folder(in slot: Int) -> URL? { held[slot] }

  func runner(of folder: URL) -> PoolRunner? {
    let path = folder.standardizedFileURL.path
    return held.first { $0.value.path == path }.flatMap { slot, _ in runners.first { $0.slot == slot } }
  }

  /// The identity of the runner an applet's scenes show in, known once that runner has started.
  func identity(of folder: URL) -> AppExtensionIdentity? { runner(of: folder)?.identity }

  /// The runners that are running an applet now, with its folder.
  var busy: [(runner: PoolRunner, folder: URL)] { runners.compactMap { runner in held[runner.slot].map { (runner, $0) } } }

  /// The applet's runner of the kind `online` names: the one it has, a free one, or the one of the applet `oldest` picks from those
  /// running in that kind, which is stopped and named as `evicted`. The caller releases a runner of the other kind first. A nil
  /// choice leaves the pool as it is.
  func claim(_ folder: URL, online: Bool, oldest: ([URL]) -> URL?) -> (runner: PoolRunner, evicted: URL?)? {
    let folder = folder.standardizedFileURL

    if let runner = runner(of: folder) {
      precondition(Self.isOnline(runner.slot) == online, "An applet's runner of the other kind was not released before a claim.")
      return (runner, nil)
    }

    let kind = runners.filter { Self.isOnline($0.slot) == online }

    if let free = kind.first(where: { held[$0.slot] == nil && !failed.contains($0.slot) }) {
      held[free.slot] = folder
      return (free, nil)
    }

    guard let evicted = oldest(kind.compactMap { held[$0.slot] }), let runner = runner(of: evicted) else { return nil }

    runner.stop()
    held[runner.slot] = folder
    return (runner, evicted)
  }

  /// Stops the applet's runner and frees it.
  func release(_ folder: URL) {
    guard let runner = runner(of: folder) else { return }

    runner.stop()
    held[runner.slot] = nil
  }

  /// The slot's process exited on its own; the slot is free again.
  func exited(_ slot: Int) { held[slot] = nil }

  /// The slot's runner did not start, and its start already ended the process, so the slot is freed and never handed out again.
  func failedToStart(_ slot: Int) {
    held[slot] = nil
    failed.insert(slot)
  }
}

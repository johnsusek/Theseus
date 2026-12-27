import ExtensionFoundation
import Foundation
import TheseusCore

/// The eight runners bundled in Theseus, each running at most one applet at a time, so applets never share a process. When every
/// runner is taken, an idle applet can give up its runner. A runner that fails to start is left out until Theseus quits.
@MainActor
final class RunnerPool {
  let runners: [PoolRunner]
  /// The applet folder each busy slot runs.
  private var held: [Int: URL] = [:]
  private(set) var failed: Set<Int> = []

  /// Whether every runner failed to start.
  var allFailed: Bool { failed.count == runners.count }

  init(calls: RunnerHostCalls) { runners = (1...8).map { PoolRunner(slot: $0, host: calls) } }

  func folder(in slot: Int) -> URL? { held[slot] }

  func runner(of folder: URL) -> PoolRunner? {
    let path = folder.standardizedFileURL.path
    return held.first { $0.value.path == path }.flatMap { slot, _ in runners.first { $0.slot == slot } }
  }

  /// The identity of the runner an applet's scenes show in, known once that runner has started.
  func identity(of folder: URL) -> AppExtensionIdentity? { runner(of: folder)?.identity }

  /// The runners that are running an applet now, with its folder.
  var busy: [(runner: PoolRunner, folder: URL)] { runners.compactMap { runner in held[runner.slot].map { (runner, $0) } } }

  /// The applet's runner: the one it has, a free one, or the one of the applet `oldest` picks from those running, which is stopped and
  /// named as `evicted`. A nil choice leaves the pool as it is.
  func claim(_ folder: URL, oldest: ([URL]) -> URL?) -> (runner: PoolRunner, evicted: URL?)? {
    let folder = folder.standardizedFileURL

    if let runner = runner(of: folder) { return (runner, nil) }

    if let free = runners.first(where: { held[$0.slot] == nil && !failed.contains($0.slot) }) {
      held[free.slot] = folder
      return (free, nil)
    }

    guard let evicted = oldest(runners.compactMap { held[$0.slot] }), let runner = runner(of: evicted) else { return nil }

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

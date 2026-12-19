import ExtensionFoundation
import Foundation

/// The eight runners bundled in the app, each running at most one artifact at a time, so artifacts never share a process. When every
/// runner is taken, the artifact shown least recently gives up its runner.
@MainActor
final class RunnerPool {
  let runners: [ExtensionRunner]
  /// The artifact folder each busy slot runs.
  private var held: [Int: URL] = [:]

  init(calls: RunnerHostCalls) { runners = (1...8).map { ExtensionRunner(slot: $0, host: calls) } }

  func folder(in slot: Int) -> URL? { held[slot] }

  func runner(of folder: URL) -> ExtensionRunner? {
    let path = folder.standardizedFileURL.path
    return held.first { $0.value.path == path }.flatMap { slot, _ in runners.first { $0.slot == slot } }
  }

  /// The identity of the runner an artifact's scenes show in, known once that runner has started.
  func identity(of folder: URL) -> AppExtensionIdentity? { runner(of: folder)?.identity }

  /// The runners that are running an artifact now, with its folder.
  var busy: [(runner: ExtensionRunner, folder: URL)] { runners.compactMap { runner in held[runner.slot].map { (runner, $0) } } }

  /// The artifact's runner: the one it has, a free one, or the one of the artifact `oldest` picks, which is stopped and named as
  /// `evicted`.
  func claim(_ folder: URL, oldest: ([URL]) -> URL?) -> (runner: ExtensionRunner, evicted: URL?) {
    let folder = folder.standardizedFileURL

    if let runner = runner(of: folder) { return (runner, nil) }

    if let free = runners.first(where: { held[$0.slot] == nil }) {
      held[free.slot] = folder
      return (free, nil)
    }

    let evicted = oldest(Array(held.values)) ?? held.values.first!
    let runner = runner(of: evicted)!

    runner.stop()
    held[runner.slot] = folder
    return (runner, evicted)
  }

  /// Stops the artifact's runner and frees it.
  func release(_ folder: URL) {
    guard let runner = runner(of: folder) else { return }

    runner.stop()
    held[runner.slot] = nil
  }

  /// The slot's process exited on its own; the slot is free again.
  func exited(_ slot: Int) { held[slot] = nil }

  func stopAll() {
    for runner in runners { runner.stop() }

    held = [:]
  }
}

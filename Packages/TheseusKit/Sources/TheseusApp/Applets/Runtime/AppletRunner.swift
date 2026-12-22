import Foundation
import TheseusCore

/// A process that runs one applet's builds: a runner of the pool, or an applet's own process. The runtime treats both alike, and takes
/// everything the process sends as coming from the folder Theseus gave it.
@MainActor
protocol AppletRunner: AnyObject {
  /// The number what the process sends is filed under: a pool slot, or an applet process's own number past the pool's.
  var slot: Int { get }
  func load(folder: URL, dylib: URL, symbol: String, generation: Int, capabilities: Set<AppletCapability>, drafts: Data?, prepare: () async throws -> Data) async throws -> RunnerContents
  func act(_ action: RunnerAction, on scene: RunnerScene) async throws -> RunnerAnswer
  func setFileChanges(folder: URL, changes: Data)
  func setCapabilities(folder: URL, capabilities: Set<AppletCapability>)
  func loadReport(folder: URL) async throws -> Data
}

extension PoolRunner: AppletRunner {}

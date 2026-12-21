import Foundation
import TheseusCore

/// A process that runs one artifact's builds: a runner of the pool, or an app's own process. The loader treats both alike, and takes
/// everything the process sends as coming from the folder Theseus gave it.
@MainActor
protocol ArtifactRunner: AnyObject {
  /// The number what the process sends is filed under: a pool slot, or an app process's own number past the pool's.
  var slot: Int { get }
  var isConnected: Bool { get }
  func load(folder: URL, dylib: URL, symbol: String, generation: Int, capabilities: Set<ArtifactCapability>, drafts: Data?, prepare: () async throws -> Data) async throws -> RunnerContents
  func act(_ action: RunnerAction, on scene: RunnerScene) async throws -> RunnerAnswer
  func setFileChanges(folder: URL, changes: Data)
  func setCapabilities(folder: URL, capabilities: Set<ArtifactCapability>)
  func loadReport(folder: URL) async throws -> Data
  func setWindow(id: String, snapshot: Data?)
}

extension ExtensionRunner: ArtifactRunner {}

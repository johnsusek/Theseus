import Foundation

/// Publishes only saved approvals. A failed stop remains in force for this launch and is included in the next save.
@MainActor
public final class ArtifactDecisions {
  private let store: ArtifactRegistryStore
  private var pendingStops: [String: Bool] = [:]
  private var readFailed = false
  public private(set) var registry = ArtifactRegistry()
  public private(set) var failure: String?

  public init(store: ArtifactRegistryStore) {
    self.store = store
    _ = refresh()
  }

  /// Reads the manifest on every call, so one changed outside Theseus takes effect at once.
  public func approval(of folder: URL) -> ArtifactApproval {
    if let crashed = pendingStops[ArtifactRegistry.key(for: folder)] { return crashed ? .crashed : .off }

    if readFailed { return .off }

    do {
      return approval(of: folder, manifest: try LocalArtifact.manifestData(in: folder))
    } catch {
      log.error("Artifact manifest in \(folder.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      return registry.approval(of: folder, check: nil)
    }
  }

  public func approval(of folder: URL, manifest: Data) -> ArtifactApproval {
    do {
      return approval(of: folder, check: try ManifestCheck(data: manifest, folder: folder, library: store.folder))
    } catch {
      return approval(of: folder, check: nil)
    }
  }

  /// Nil for a manifest that does not decode.
  public func approval(of folder: URL, check: ManifestCheck?) -> ArtifactApproval {
    if let crashed = pendingStops[ArtifactRegistry.key(for: folder)] { return crashed ? .crashed : .off }
    if readFailed { return .off }

    return registry.approval(of: folder, check: check)
  }

  @discardableResult
  public func refresh() -> Bool {
    do {
      registry = try store.readRegistry()
      if readFailed && pendingStops.isEmpty { failure = nil }

      readFailed = false
      return true
    } catch {
      readFailed = true
      failure = String(localized: .extensionRegistryRead(path: store.registryFile.path, reason: error.localizedDescription))
      return false
    }
  }

  @discardableResult
  public func edit(stopping stop: (path: String, crashed: Bool)? = nil, _ change: (inout ArtifactRegistry) -> Void) -> Bool {
    if let stop { pendingStops[stop.path] = stop.crashed }

    guard refresh() else { return false }

    var next = registry

    for (path, crashed) in pendingStops {
      next.artifacts[path, default: .init()].enabled = false
      next.artifacts[path, default: .init()].crashed = crashed
    }

    change(&next)

    do {
      if next != registry { try store.writeRegistry(next) }

      registry = next
      pendingStops = [:]
      failure = nil
      return true
    } catch {
      failure = String(localized: .extensionRegistrySave(path: store.registryFile.path, reason: error.localizedDescription))
      return false
    }
  }

  public var notice: String? {
    guard let failure else { return nil }

    return pendingStops.isEmpty ? failure : String(localized: .extensionRegistryStop(failure: failure))
  }
}

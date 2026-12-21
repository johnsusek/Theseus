import Foundation
import TheseusStorage

/// Holds the registry and publishes only saved decisions. A registry file that does not read denies every query until it reads
/// again. A failed stop remains in force for this launch and is included in the next save.
@MainActor
public final class ArtifactDecisions {
  private let library: URL
  private var stored: StoredValue<ArtifactRegistry>
  private var pendingStops: [String: Bool] = [:]
  public private(set) var failure: String?

  public init(library: URL) {
    self.library = library
    stored = StoredValue(ArtifactRegistry.file(in: library), default: ArtifactRegistry())
    noteRead(wasUnreadable: false)
  }

  /// The registry as last read, nil while its file does not read, so nothing is granted from a registry that may be out of date.
  public var readable: ArtifactRegistry? { stored.readError == nil ? stored.value : nil }

  /// The registry to judge `folder` by: nil while the artifact is stopped in this launch or the registry does not read.
  private func registry(for folder: URL) -> ArtifactRegistry? { pendingStops[ArtifactRegistry.key(for: folder)] == nil ? readable : nil }

  /// Reads the manifest on every call, so one changed outside Theseus takes effect at once.
  public func approval(of folder: URL) -> ArtifactApproval {
    if let crashed = pendingStops[ArtifactRegistry.key(for: folder)] { return crashed ? .crashed : .off }

    return readable?.approval(of: folder, library: library) ?? .off
  }

  /// Whether a native artifact may run now: not stopped in this launch, a registry that reads, and `ArtifactRegistry.mayServe`.
  public func mayServe(_ folder: URL) -> Bool { registry(for: folder)?.mayServe(folder, as: .native, library: library) != nil }

  /// The same, judged on a manifest the caller read and goes on to use, so the decision and the use see the same bytes.
  public func mayServe(_ folder: URL, check: ManifestCheck) -> Bool { registry(for: folder)?.approval(of: folder, check: check) == .on }

  /// What an `ask` from `folder` on `date` would come to, judged on the registry as last read without saving anything, so only a call
  /// that will count goes on to an edit. Throws the registry's notice while it does not read.
  public func askOutcome(by folder: URL, on date: Date) throws -> ArtifactRegistry.AskOutcome {
    if let error = stored.readError { throw ToolFailure(notice ?? error.localizedDescription) }

    var registry = stored.value
    return registry.spendAsk(by: folder, on: date)
  }

  @discardableResult
  public func refresh() -> Bool {
    let wasUnreadable = stored.readError != nil

    stored.reload()
    return noteRead(wasUnreadable: wasUnreadable)
  }

  /// A read failure's notice stays until the file reads; a save failure's stays until the next save.
  @discardableResult
  private func noteRead(wasUnreadable: Bool) -> Bool {
    guard let error = stored.readError else {
      if wasUnreadable && pendingStops.isEmpty { failure = nil }

      return true
    }

    failure = String(localized: .extensionRegistryRead(path: stored.file.url.path, reason: error.localizedDescription))
    return false
  }

  @discardableResult
  public func edit(stopping stop: (path: String, crashed: Bool)? = nil, _ change: (inout ArtifactRegistry) -> Void) -> Bool {
    if let stop { pendingStops[stop.path] = stop.crashed }

    guard refresh() else { return false }

    var next = stored.value

    for (path, crashed) in pendingStops {
      next.artifacts[path, default: .init()].enabled = false
      next.artifacts[path, default: .init()].crashed = crashed
    }

    change(&next)

    do {
      if next != stored.value { try stored.save(next) }

      pendingStops = [:]
      failure = nil
      return true
    } catch {
      failure = String(localized: .extensionRegistrySave(path: stored.file.url.path, reason: error.localizedDescription))
      return false
    }
  }

  public var notice: String? {
    guard let failure else { return nil }

    return pendingStops.isEmpty ? failure : String(localized: .extensionRegistryStop(failure: failure))
  }
}

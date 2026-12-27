import Foundation
import TheseusStorage

/// Holds the registry and publishes only saved decisions. A registry file that does not read denies every query until it reads
/// again. A failed stop remains in force for this launch and is included in the next save. A crash is never saved, so an applet that
/// crashed runs again after a relaunch.
@MainActor
public final class AppletDecisions {
  private var stored: StoredValue<LibraryRegistry>
  private var pendingStops: Set<String> = []
  /// The applets that crashed their runner in this launch and were not restarted, by registry key.
  private var crashes: Set<String> = []
  /// Why the registry last failed to read or save, nil once it reads and saves again.
  public private(set) var failure: String?

  /// Reads the registry file in `directory`.
  public init(directory: URL) {
    stored = StoredValue(LibraryRegistry.file(in: directory), default: LibraryRegistry())
    noteRead(wasUnreadable: false)
  }

  /// The registry as last read, nil while its file does not read, so nothing is granted from a registry that may be out of date.
  public var readable: LibraryRegistry? { stored.readError == nil ? stored.value : nil }

  /// The registry to judge `folder` by: nil while the applet is stopped in this launch or the registry does not read.
  private func registry(for folder: URL) -> LibraryRegistry? {
    let key = LibraryRegistry.key(for: folder)
    return pendingStops.contains(key) || crashes.contains(key) ? nil : readable
  }

  /// Reads the manifest on every call, so one changed outside Theseus takes effect at once.
  public func approval(of folder: URL) -> AppletApproval {
    let key = LibraryRegistry.key(for: folder)
    if crashes.contains(key) { return .crashed }
    if pendingStops.contains(key) { return .off }

    return readable?.approval(of: folder) ?? .off
  }

  /// Marks the applet with registry key `path` as crashed for this launch, so it does not run until ``clearCrash(at:)``.
  public func recordCrash(at path: String) { crashes.insert(path) }

  /// Lets the applet with registry key `path` run again after a crash.
  public func clearCrash(at path: String) { crashes.remove(path) }

  /// Whether an applet may run now: not stopped in this launch, a registry that reads, and `LibraryRegistry.mayServe`.
  public func mayServe(_ folder: URL) -> Bool { registry(for: folder)?.mayServe(folder, as: .applet) != nil }

  /// The same, judged on a manifest the caller read and goes on to use, so the decision and the use see the same bytes.
  public func mayServe(_ folder: URL, check: ManifestCheck) -> Bool { registry(for: folder)?.approval(of: folder, check: check) == .on }

  /// What an `ask` from `folder` on `date` would come to, judged on the registry as last read without saving anything, so only a call
  /// that will count goes on to an edit. Throws the registry's notice while it does not read.
  public func askOutcome(by folder: URL, on date: Date) throws -> LibraryRegistry.AskOutcome {
    if let error = stored.readError { throw ToolFailure(notice ?? error.localizedDescription) }

    var registry = stored.value
    return registry.spendAsk(by: folder, on: date)
  }

  /// Reads the registry file again and returns whether it read.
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

    failure = String(localized: .appletRegistryRead(path: stored.file.url.path, reason: error.localizedDescription))
    return false
  }

  /// Applies `change` to the registry as it is on disk and saves it. Returns whether the read and save worked.
  ///
  /// `stop` names a registry key to turn off. It stays off for this launch even when the save fails, and later edits save it.
  @discardableResult
  public func edit(stopping stop: String? = nil, _ change: (inout LibraryRegistry) -> Void) -> Bool {
    if let stop { pendingStops.insert(stop) }

    guard refresh() else { return false }

    var next = stored.value

    for path in pendingStops {
      next.entries[path, default: .init()].enabled = false
    }

    change(&next)

    do {
      if next != stored.value { try stored.save(next) }

      pendingStops = []
      failure = nil
      return true
    } catch {
      failure = String(localized: .appletRegistrySave(path: stored.file.url.path, reason: error.localizedDescription))
      return false
    }
  }

  /// The text to show for ``failure``, saying so when a stop is in force but not saved; nil when there is no failure.
  public var notice: String? {
    guard let failure else { return nil }

    return pendingStops.isEmpty ? failure : String(localized: .appletRegistryStop(failure: failure))
  }
}

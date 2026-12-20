import Foundation
import MachO
import Observation
import SwiftUI
@_spi(Host) import TheseusExtensionKit

/// The artifact this process runs and the scenes its newest build declares. Reloading a build leaves the previous build mapped
/// until the process ends.
@MainActor @Observable
final class Runner {
  static let shared = Runner()

  private(set) var extensions: [String: RunningExtension] = [:]
  /// Each extension's context in each window, by artifact id then window id. Contexts last across builds.
  @ObservationIgnored private var contexts: [String: [String: TheseusContext]] = [:]
  /// Each extension's data files, by artifact id, which arrive before its first build loads.
  @ObservationIgnored private var files: [String: ExtensionData] = [:]
  /// The windows Theseus has sent, by id.
  @ObservationIgnored private var windows: [String: ExtensionWindow] = [:]
  /// The capabilities Theseus granted each artifact with its newest build, by artifact id.
  @ObservationIgnored private var grants: [String: Set<String>] = [:]
  /// The connection from Theseus, which takes what extensions log and ask for.
  @ObservationIgnored var host: NSXPCConnection?
  /// An app's shell opens its own windows. A runner has none, so it leaves this nil and Theseus refuses the request.
  @ObservationIgnored var openWindow: ((String) throws -> Void)?
  @ObservationIgnored private var containerArtifact: String?

  func load(artifact: String, dylib: String, symbol: String, generation: Int, capabilities: Set<String>, wipe: Bool, files: Data, drafts: Data?) throws -> RunnerContents {
    guard containerArtifact == nil || containerArtifact == artifact else { throw RunnerFailure(description: "The runner already runs another artifact.") }
    // Two loads waiting on one runner start can arrive in either order.
    guard generation >= extensions[artifact]?.generation ?? 0 else { throw RunnerFailure(description: "A newer build is already loaded.") }

    let fresh = containerArtifact == nil

    if fresh {
      if wipe { try Container.empty() }

      containerArtifact = artifact
    }

    try setFiles(files, for: artifact)

    // Later loads in this process already hold the edits these drafts mirror.
    if fresh, let drafts, !drafts.isEmpty {
      do {
        try data(for: artifact).restore(drafts)
      } catch {
        ContextHost(artifact: artifact, window: nil).log("Unsaved edits from the last run could not be restored: \(error)")
      }
    }

    guard let handle = dlopen(dylib, RTLD_NOW | RTLD_LOCAL) else { throw RunnerFailure(description: String(cString: dlerror())) }
    guard let entry = dlsym(handle, symbol) else { throw RunnerFailure(description: "The build has no \(symbol).") }

    let make = unsafeBitCast(entry, to: (@convention(c) () -> UnsafeMutableRawPointer).self)
    let main = Unmanaged<ArtifactBox>.fromOpaque(make()).takeRetainedValue().type.init()
    let contributions = main.contributions
    let tabs = contributions.compactMap { $0 as? ViewerTab }
    let lists = contributions.compactMap { $0 as? SidebarList }
    let windows = contributions.compactMap { $0 as? AppWindow }
    let contents = RunnerContents(
      tabs: tabs.map { RunnerContents.Item(id: $0.id, title: $0.title, systemImage: $0.systemImage) },
      lists: lists.map { RunnerContents.Item(id: $0.id, title: $0.title, systemImage: $0.systemImage) },
      windows: windows.map { RunnerContents.Item(id: $0.id, title: $0.title, systemImage: "") },
      image: Self.imageUUID(of: entry)?.uuidString
    )
    guard contents.isValid else { throw RunnerFailure(description: "The app declared invalid tabs, lists or windows.") }

    stopTasks(artifact)
    data(for: artifact).resetDecoders()
    setCapabilities(capabilities, for: artifact)
    extensions[artifact] = RunningExtension(tabs: tabs, lists: lists, windows: windows, generation: generation)
    return contents
  }

  /// An app's shell that reconnects takes the next Theseus's builds, whose generations count from 1 again.
  func resetGenerations() {
    extensions = extensions.mapValues { RunningExtension(tabs: $0.tabs, lists: $0.lists, windows: $0.windows, generation: 0) }
  }

  /// The artifact's context in a window, made on first use.
  func context(for artifact: String, window id: String) -> TheseusContext {
    if let context = contexts[artifact]?[id] { return context }

    let context = TheseusContext(host: ContextHost(artifact: artifact, window: id), data: data(for: artifact), window: window(id))

    context.capabilities = grants[artifact, default: []]

    contexts[artifact, default: [:]][id] = context
    return context
  }

  func data(for artifact: String) -> ExtensionData {
    if let data = files[artifact] { return data }

    let data = ExtensionData(host: ContextHost(artifact: artifact, window: nil))

    files[artifact] = data
    return data
  }

  private func window(_ id: String) -> ExtensionWindow {
    if let window = windows[id] { return window }

    let window = ExtensionWindow()

    windows[id] = window
    return window
  }

  func setFiles(_ encoded: Data, for artifact: String) throws {
    let snapshot = try JSONDecoder().decode(RunnerFiles.self, from: encoded)
    data(for: artifact).setFiles(snapshot.files, failures: snapshot.failures, listingFailure: snapshot.listingFailure, revision: snapshot.revision)
  }

  func setFileChanges(_ encoded: Data, for artifact: String) throws {
    let changes = try JSONDecoder().decode(RunnerFileChanges.self, from: encoded)
    let files = Dictionary(changes.files.map { ($0.name, $0.data) }) { $1 }
    let failures = Dictionary(changes.files.compactMap { file in file.failure.map { (file.name, $0) } }) { $1 }

    data(for: artifact).setFileChanges(files, failures: failures, listingFailure: changes.listingFailure, revision: changes.revision)
  }

  /// Takes a window's new state, or with nil, ends its event streams and tasks and forgets it.
  func setWindow(_ id: String, _ snapshot: WindowSnapshot?) {
    guard let snapshot else {
      windows.removeValue(forKey: id)?.close()

      for artifact in contexts.keys {
        contexts[artifact]?.removeValue(forKey: id)?.cancelTasks()
      }

      return
    }

    window(id).update(snapshot)
  }

  private func stopTasks(_ artifact: String) {
    for context in contexts[artifact, default: [:]].values { context.cancelTasks() }
  }

  func setCapabilities(_ capabilities: Set<String>, for artifact: String) {
    grants[artifact] = capabilities

    for context in contexts[artifact, default: [:]].values { context.capabilities = capabilities }
  }

  /// The Mach-O UUID of the image holding `symbol`.
  private static func imageUUID(of symbol: UnsafeMutableRawPointer) -> UUID? {
    var info = Dl_info()
    guard dladdr(symbol, &info) != 0, let base = info.dli_fbase else { return nil }

    let header = base.load(as: mach_header_64.self)
    var command = UnsafeRawPointer(base).advanced(by: MemoryLayout<mach_header_64>.size)

    for _ in 0..<header.ncmds {
      let load = command.load(as: load_command.self)

      if load.cmd == LC_UUID { return UUID(uuid: command.load(as: uuid_command.self).uuid) }

      command = command.advanced(by: Int(load.cmdsize))
    }

    return nil
  }
}

/// One extension's newest build as its tabs, lists and windows show it.
struct RunningExtension {
  let tabs: [ViewerTab]
  let lists: [SidebarList]
  let windows: [AppWindow]
  let generation: Int

  /// The view of a scene's tab, list or window, nil once the build no longer declares it.
  @MainActor
  func content(for scene: RunnerScene) -> AnyView? {
    switch scene.surface {
    case .tab: tabs.first { $0.id == scene.item }?.content()
    case .list: lists.first { $0.id == scene.item }?.content()
    case .window: windows.first { $0.id == scene.item }?.content()
    }
  }
}

struct RunnerFailure: LocalizedError, CustomStringConvertible {
  let description: String
  var errorDescription: String? { description }
}

/// Sends what an extension logs, writes and asks for to Theseus. Data files have no window, so their host has none.
@MainActor
final class ContextHost: ExtensionHost {
  private let artifact: String
  private let window: String?

  init(artifact: String, window: String?) {
    self.artifact = artifact
    self.window = window
  }

  private var proxy: ExtensionRunnerHostProtocol? { Runner.shared.host?.remoteObjectProxy as? ExtensionRunnerHostProtocol }

  func log(_ line: String) { proxy?.log(line: line) }

  func keepDrafts(_ drafts: Data) { proxy?.keepDrafts(drafts: drafts) }

  func write(_ name: String, _ data: Data, replacing expected: Data?) async throws {
    try await change { proxy, reply in proxy.write(name: name, data: data, replacing: expected, reply: reply) }
  }

  func remove(_ name: String, replacing expected: Data?) async throws {
    try await change { proxy, reply in proxy.remove(name: name, replacing: expected, reply: reply) }
  }

  private func change(_ send: (ExtensionRunnerHostProtocol, @escaping @Sendable (Data?, String?) -> Void) -> Void) async throws {
    // A rejected save still returns the current file so Retry can use it.
    let (encoded, failure) = try await call(send)

    if let encoded { try Runner.shared.setFileChanges(encoded, for: artifact) }

    if let failure { throw RunnerFailure(description: failure) }
    guard encoded != nil else { throw RunnerFailure(description: "Theseus did not confirm the save.") }
  }

  func request(_ request: ContextRequest) async throws -> Data {
    guard let window else { throw RunnerFailure(description: "This context has no window.") }

    if case .openWindow(let id) = request, let open = Runner.shared.openWindow {
      try open(id)
      return Data("null".utf8)
    }

    let encoded = try JSONEncoder().encode(request)
    let (reply, failure) = try await call { proxy, reply in proxy.request(window: window, request: encoded, reply: reply) }

    if let failure { throw RunnerFailure(description: failure) }
    guard let reply else { throw RunnerFailure(description: "Theseus did not reply.") }

    return reply
  }

  /// Makes one call that Theseus answers with data, why it failed, or both. NSXPC calls exactly one of the reply and the error handler.
  private func call(_ send: (ExtensionRunnerHostProtocol, @escaping @Sendable (Data?, String?) -> Void) -> Void) async throws -> (Data?, String?) {
    try await withCheckedThrowingContinuation { continuation in
      let proxy = Runner.shared.host?.remoteObjectProxyWithErrorHandler { @Sendable error in continuation.resume(throwing: error) } as? ExtensionRunnerHostProtocol
      guard let proxy else { return continuation.resume(throwing: RunnerFailure(description: "Theseus is disconnected.")) }

      send(proxy) { data, failure in continuation.resume(returning: (data, failure)) }
    }
  }
}

/// Takes Theseus's calls, which arrive off the main thread, onto it. An app's shell adds its own calls to it.
class RunnerService: NSObject, ExtensionRunnerProtocol {
  func probe(reply: @escaping @Sendable () -> Void) { reply() }

  func load(artifact: String, dylib: String, symbol: String, generation: Int, capabilities: [String], wipe: Bool, files: Data, drafts: Data?, reply: @escaping @Sendable (Data?, String?) -> Void) {
    Task { @MainActor in
      do {
        reply(try JSONEncoder().encode(Runner.shared.load(artifact: artifact, dylib: dylib, symbol: symbol, generation: generation, capabilities: Set(capabilities), wipe: wipe, files: files, drafts: drafts)), nil)
      } catch {
        reply(nil, String(describing: error))
      }
    }
  }

  func act(scene: String, action: Data, reply: @escaping @Sendable (Data?, String?) -> Void) {
    Task { @MainActor in
      do {
        let answer = try await SceneTools.tools(for: scene).act(JSONDecoder().decode(RunnerAction.self, from: action))

        reply(try JSONEncoder().encode(answer), nil)
      } catch {
        reply(nil, String(describing: error))
      }
    }
  }

  func setFileChanges(artifact: String, changes: Data) {
    Task { @MainActor in
      do {
        try Runner.shared.setFileChanges(changes, for: artifact)
      } catch {
        ContextHost(artifact: artifact, window: nil).log("Theseus sent data files that do not decode: \(error)")
      }
    }
  }

  func loadReport(artifact: String, reply: @escaping @Sendable (Data?, String?) -> Void) {
    Task { @MainActor in
      do {
        reply(try JSONEncoder().encode(Runner.shared.data(for: artifact).loadReport()), nil)
      } catch {
        reply(nil, String(describing: error))
      }
    }
  }

  func setWindow(id: String, snapshot: Data?) {
    Task { @MainActor in
      do {
        Runner.shared.setWindow(id, try snapshot.map { try JSONDecoder().decode(WindowSnapshot.self, from: $0) })
      } catch {
        NSLog("Theseus sent a window that does not decode: %@", String(describing: error))
      }
    }
  }

  func setCapabilities(artifact: String, capabilities: [String]) {
    Task { @MainActor in Runner.shared.setCapabilities(Set(capabilities), for: artifact) }
  }
}

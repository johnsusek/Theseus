import Foundation
import MachO
import Observation
import SwiftUI
@_spi(Host) import TheseusAppletKit

/// The applet this process runs and the scenes its newest build declares. Reloading a build leaves the previous build mapped
/// until the process ends.
@MainActor @Observable
final class Runner {
  static let shared = Runner()

  private(set) var applets: [String: RunningApplet] = [:]
  /// Each applet's context in each window, by applet id then window id. Contexts last across builds.
  @ObservationIgnored private var contexts: [String: [String: TheseusContext]] = [:]
  /// Each applet's data files, by applet id, which arrive before its first build loads.
  @ObservationIgnored private var files: [String: AppletData] = [:]
  /// The windows Theseus has sent, by id.
  @ObservationIgnored private var windows: [String: HostWindow] = [:]
  /// The capabilities Theseus granted each applet with its newest build, by applet id.
  @ObservationIgnored private var grants: [String: Set<AppletCapability>] = [:]
  /// The connection from Theseus, which takes what applets log and ask for.
  @ObservationIgnored var host: NSXPCConnection?
  /// An applet's shell opens its own windows. A runner has none, so it leaves this nil and Theseus refuses the request.
  @ObservationIgnored var openWindow: ((String) throws -> Void)?
  @ObservationIgnored private var containerApplet: String?

  func load(applet: String, dylib: String, symbol: String, generation: Int, capabilities: Set<AppletCapability>, wipe: Bool, files: Data, drafts: Data?) throws -> RunnerContents {
    guard containerApplet == nil || containerApplet == applet else { throw RunnerFailure(description: "The runner already runs another applet.") }
    // Two loads waiting on one runner start can arrive in either order.
    guard generation >= applets[applet]?.generation ?? 0 else { throw RunnerFailure(description: "A newer build is already loaded.") }

    let fresh = containerApplet == nil

    if fresh {
      if wipe { try Container.empty() }

      containerApplet = applet
    }

    try setFiles(files, for: applet)

    // Later loads in this process already hold the edits these drafts mirror.
    if fresh, let drafts, !drafts.isEmpty {
      do {
        try data(for: applet).restore(drafts)
      } catch {
        ContextHost(applet: applet, window: nil).log("Unsaved edits from the last run could not be restored: \(error)")
      }
    }

    guard let handle = dlopen(dylib, RTLD_NOW | RTLD_LOCAL) else { throw RunnerFailure(description: String(cString: dlerror())) }
    guard let entry = dlsym(handle, symbol) else { throw RunnerFailure(description: "The build has no \(symbol).") }

    let make = unsafeBitCast(entry, to: (@convention(c) () -> UnsafeMutableRawPointer).self)
    let main = Unmanaged<AppletBox>.fromOpaque(make()).takeRetainedValue().type.init()
    let contributions = main.contributions
    let tabs = contributions.compactMap { $0 as? ViewerTab }
    let lists = contributions.compactMap { $0 as? SidebarList }
    let windows = contributions.compactMap { $0 as? AppletWindow }
    let contents = RunnerContents(tabs: tabs.map(\.mount), lists: lists.map(\.mount), windows: windows.map(\.mount), image: Self.imageUUID(of: entry)?.uuidString)
    guard contents.isValid else { throw RunnerFailure(description: "The applet declared invalid tabs, lists or windows.") }

    stopTasks(applet)
    data(for: applet).resetDecoders()
    setCapabilities(capabilities, for: applet)
    applets[applet] = RunningApplet(tabs: tabs, lists: lists, windows: windows, generation: generation)
    return contents
  }

  /// An applet's shell that reconnects takes the next Theseus's builds, whose generations count from 1 again.
  func resetGenerations() {
    applets = applets.mapValues { RunningApplet(tabs: $0.tabs, lists: $0.lists, windows: $0.windows, generation: 0) }
  }

  /// The applet's context in a window, made on first use.
  func context(for applet: String, window id: String) -> TheseusContext {
    if let context = contexts[applet]?[id] { return context }

    let context = TheseusContext(host: ContextHost(applet: applet, window: id), data: data(for: applet), window: window(id))

    context.capabilities = grants[applet, default: []]

    contexts[applet, default: [:]][id] = context
    return context
  }

  func data(for applet: String) -> AppletData {
    if let data = files[applet] { return data }

    let data = AppletData(host: ContextHost(applet: applet, window: nil))

    files[applet] = data
    return data
  }

  private func window(_ id: String) -> HostWindow {
    if let window = windows[id] { return window }

    let window = HostWindow()

    windows[id] = window
    return window
  }

  func setFiles(_ encoded: Data, for applet: String) throws {
    let snapshot = try JSONDecoder().decode(RunnerFiles.self, from: encoded)
    data(for: applet).setFiles(snapshot.files, failures: snapshot.failures, listingFailure: snapshot.listingFailure, revision: snapshot.revision)
  }

  func setFileChanges(_ encoded: Data, for applet: String) throws {
    let changes = try JSONDecoder().decode(RunnerFileChanges.self, from: encoded)
    let files = Dictionary(changes.files.map { ($0.name, $0.data) }) { $1 }
    let failures = Dictionary(changes.files.compactMap { file in file.failure.map { (file.name, $0) } }) { $1 }

    data(for: applet).setFileChanges(files, failures: failures, listingFailure: changes.listingFailure, revision: changes.revision)
  }

  /// Takes a window's new state, or with nil, ends its event streams and tasks and forgets it.
  func setWindow(_ id: String, _ snapshot: WindowSnapshot?) {
    guard let snapshot else {
      windows.removeValue(forKey: id)?.close()

      for applet in contexts.keys {
        contexts[applet]?.removeValue(forKey: id)?.cancelTasks()
      }

      return
    }

    window(id).update(snapshot)
  }

  private func stopTasks(_ applet: String) {
    for context in contexts[applet, default: [:]].values { context.cancelTasks() }
  }

  func setCapabilities(_ capabilities: Set<AppletCapability>, for applet: String) {
    grants[applet] = capabilities

    for context in contexts[applet, default: [:]].values { context.capabilities = capabilities }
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

/// One applet's newest build as its tabs, lists and windows show it.
struct RunningApplet {
  let tabs: [ViewerTab]
  let lists: [SidebarList]
  let windows: [AppletWindow]
  let generation: Int

  /// The view of a scene's tab, list or window, nil once the build no longer declares it.
  @MainActor
  func content(for scene: RunnerScene) -> AnyView? {
    switch scene.surface {
    case .tab: tabs.first { $0.mount.id == scene.item }?.content()
    case .list: lists.first { $0.mount.id == scene.item }?.content()
    case .window: windows.first { $0.mount.id == scene.item }?.content()
    }
  }
}

struct RunnerFailure: LocalizedError, CustomStringConvertible {
  let description: String
  var errorDescription: String? { description }
}

/// Sends what an applet logs, writes and asks for to Theseus. Data files have no window, so their host has none.
@MainActor
final class ContextHost: AppletHost {
  private let applet: String
  private let window: String?

  init(applet: String, window: String?) {
    self.applet = applet
    self.window = window
  }

  func log(_ line: String) { post(.log(line)) }

  func keepDrafts(_ drafts: Data) { post(.keepDrafts(drafts)) }

  func write(_ name: String, _ data: Data, replacing expected: Data?) async throws { try await change(.write(name: name, data: data, expected: expected)) }

  func remove(_ name: String, replacing expected: Data?) async throws { try await change(.remove(name: name, expected: expected)) }

  private func change(_ call: HostCall) async throws {
    // A rejected save still returns the current file so Retry can use it.
    let (encoded, failure) = try await send(call)

    if let encoded { try Runner.shared.setFileChanges(encoded, for: applet) }

    if let failure { throw RunnerFailure(description: failure) }
    guard encoded != nil else { throw RunnerFailure(description: "Theseus did not confirm the save.") }
  }

  func request(_ request: ContextRequest) async throws -> Data {
    guard let window else { throw RunnerFailure(description: "This context has no window.") }

    if case .openWindow(let id) = request, let open = Runner.shared.openWindow {
      try open(id)
      return Data("null".utf8)
    }

    let (reply, failure) = try await send(.request(window: window, request: JSONEncoder().encode(request)))

    if let failure { throw RunnerFailure(description: failure) }
    guard let reply else { throw RunnerFailure(description: "Theseus did not reply.") }

    return reply
  }

  private func post(_ call: HostPost) {
    do {
      let message = try call.message()
      (Runner.shared.host?.remoteObjectProxy as? AppletRunnerHostProtocol)?.post(message)
    } catch {
      NSLog("A message to Theseus was not encoded: %@", String(describing: error))
    }
  }

  /// Makes one call that Theseus answers with data, why it failed, or both. NSXPC calls exactly one of the reply and the error handler.
  private func send(_ call: HostCall) async throws -> (Data?, String?) {
    let message = try call.message()

    return try await withCheckedThrowingContinuation { continuation in
      let proxy = Runner.shared.host?.remoteObjectProxyWithErrorHandler { @Sendable error in continuation.resume(throwing: error) } as? AppletRunnerHostProtocol
      guard let proxy else { return continuation.resume(throwing: RunnerFailure(description: "Theseus is disconnected.")) }

      proxy.send(message) { data, failure in continuation.resume(returning: (data, failure)) }
    }
  }
}

/// Takes Theseus's calls, which arrive off the main thread, onto it. An applet's shell answers some of them its own way and adds calls of
/// its own. It holds no state, so it is sendable.
class RunnerService: NSObject, AppletRunnerProtocol, @unchecked Sendable {
  func send(_ call: Data, reply: @escaping @Sendable (Data?, String?) -> Void) {
    let decoded: RunnerCall

    do {
      decoded = try RunnerCall(message: call)
    } catch {
      return reply(nil, String(describing: error))
    }

    // Theseus waits only 2 s for this process's id after connecting, so a main thread busy at launch must not hold the probe.
    if case .probe = decoded { return reply(Data(), nil) }

    Task { @MainActor in
      do {
        reply(try await answer(decoded), nil)
      } catch {
        reply(nil, String(describing: error))
      }
    }
  }

  func post(_ call: Data) {
    let decoded: RunnerPost

    do {
      decoded = try RunnerPost(message: call)
    } catch {
      return NSLog("Theseus sent a message that does not decode: %@", String(describing: error))
    }

    Task { @MainActor in take(decoded) }
  }

  @MainActor func answer(_ call: RunnerCall) async throws -> Data {
    switch call {
    case .probe: Data()
    case .load(let load): try JSONEncoder().encode(Runner.shared.load(applet: load.applet, dylib: load.dylib, symbol: load.symbol, generation: load.generation, capabilities: Set(load.capabilities), wipe: load.wipe, files: load.files, drafts: load.drafts))
    case .act(let scene, let action): try JSONEncoder().encode(await SceneTools.tools(for: scene).act(action))
    case .loadReport(let applet): try JSONEncoder().encode(Runner.shared.data(for: applet).loadReport())
    }
  }

  @MainActor private func take(_ post: RunnerPost) {
    switch post {
    case .setFileChanges(let applet, let changes):
      do {
        try Runner.shared.setFileChanges(changes, for: applet)
      } catch {
        ContextHost(applet: applet, window: nil).log("Theseus sent data files that do not decode: \(error)")
      }
    case .setWindow(let id, let snapshot):
      do {
        Runner.shared.setWindow(id, try snapshot.map { try JSONDecoder().decode(WindowSnapshot.self, from: $0) })
      } catch {
        NSLog("Theseus sent a window that does not decode: %@", String(describing: error))
      }
    case .setCapabilities(let applet, let capabilities):
      Runner.shared.setCapabilities(Set(capabilities), for: applet)
    }
  }
}

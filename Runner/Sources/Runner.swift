import Foundation
import MachO
import Observation
@_spi(Host) import TheseusExtensionKit

/// The extensions loaded in this process, by folder path, each its newest build's `Main()`. A build is never unloaded, so every reload
/// leaves the one before mapped until the process ends.
@MainActor @Observable
final class Runner {
  static let shared = Runner()

  private(set) var extensions: [String: RunningExtension] = [:]
  @ObservationIgnored private var contexts: [String: TheseusContext] = [:]
  /// The connection from Theseus, which takes what extensions log.
  @ObservationIgnored var host: NSXPCConnection?

  func load(folder: String, dylib: String, symbol: String, generation: Int) throws -> RunnerContents {
    guard let handle = dlopen(dylib, RTLD_NOW | RTLD_LOCAL) else { throw RunnerFailure(description: String(cString: dlerror())) }
    guard let entry = dlsym(handle, symbol) else { throw RunnerFailure(description: "\(dylib) has no \(symbol).") }

    let make = unsafeBitCast(entry, to: (@convention(c) () -> UnsafeMutableRawPointer).self)
    let main = Unmanaged<ExtensionBox>.fromOpaque(make()).takeRetainedValue().type.init()
    let tabs = main.viewerTabs

    extensions[folder] = RunningExtension(tabs: tabs, context: context(for: folder), generation: generation)
    return RunnerContents(name: main.name, tabs: tabs.map { RunnerContents.Tab(id: $0.id, title: $0.title, systemImage: $0.systemImage) }, image: Self.imageUUID(of: entry)?.uuidString)
  }

  /// The folder's context, made on first use, which lasts across builds. A native artifact's files arrive before its first build loads.
  func context(for folder: String) -> TheseusContext {
    if let context = contexts[folder] { return context }

    let context = TheseusContext(host: ContextHost(folder: folder))

    contexts[folder] = context
    return context
  }

  func setFiles(_ data: Data, for folder: String) throws {
    let snapshot = try JSONDecoder().decode(RunnerFiles.self, from: data)
    context(for: folder).setFiles(snapshot.files, failures: snapshot.failures, listingFailure: snapshot.listingFailure, revision: snapshot.revision)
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

/// One extension's newest build as its tabs show it. The context lasts across builds.
struct RunningExtension {
  let tabs: [ViewerTab]
  let context: TheseusContext
  let generation: Int
}

struct RunnerFailure: LocalizedError, CustomStringConvertible {
  let description: String
  var errorDescription: String? { description }
}

/// Sends what an extension logs to Theseus.
@MainActor
final class ContextHost: ExtensionHost {
  private let folder: String

  init(folder: String) { self.folder = folder }

  private var proxy: ExtensionRunnerHostProtocol? { Runner.shared.host?.remoteObjectProxy as? ExtensionRunnerHostProtocol }

  func log(_ line: String) { proxy?.log(folder: folder, line: line) }

  func write(_ name: String, _ data: Data, replacing expected: Data?) async throws {
    let (snapshot, failure): (Data?, String?) = try await withCheckedThrowingContinuation { continuation in
      let proxy = Runner.shared.host?.remoteObjectProxyWithErrorHandler { @Sendable error in continuation.resume(throwing: error) } as? ExtensionRunnerHostProtocol
      guard let proxy else { return continuation.resume(throwing: RunnerFailure(description: "Theseus is disconnected.")) }

      proxy.write(folder: folder, name: name, data: data, replacing: expected) { snapshot, failure in
        continuation.resume(returning: (snapshot, failure))
      }
    }

    if let snapshot { try Runner.shared.setFiles(snapshot, for: folder) }
    if let failure { throw RunnerFailure(description: failure) }
    guard snapshot != nil else { throw RunnerFailure(description: "Theseus did not confirm the save.") }
  }
}

/// Takes Theseus's calls, which arrive off the main thread, onto it.
final class RunnerService: NSObject, ExtensionRunnerProtocol {
  func load(folder: String, dylib: String, symbol: String, generation: Int, files: Data?, reply: @escaping @Sendable (Data?, String?) -> Void) {
    Task { @MainActor in
      do {
        if let files { try Runner.shared.setFiles(files, for: folder) }

        reply(try JSONEncoder().encode(Runner.shared.load(folder: folder, dylib: dylib, symbol: symbol, generation: generation)), nil)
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

  func setFiles(folder: String, files: Data) {
    Task { @MainActor in
      do {
        try Runner.shared.setFiles(files, for: folder)
      } catch {
        Runner.shared.context(for: folder).log("Theseus sent data files that do not decode: \(error)")
      }
    }
  }
}

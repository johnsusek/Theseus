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

struct RunnerFailure: Error, CustomStringConvertible {
  let description: String
}

/// Sends what an extension logs to Theseus.
@MainActor
final class ContextHost: ExtensionHost {
  private let folder: String

  init(folder: String) { self.folder = folder }

  private var proxy: ExtensionRunnerHostProtocol? { Runner.shared.host?.remoteObjectProxy as? ExtensionRunnerHostProtocol }

  func log(_ line: String) { proxy?.log(folder: folder, line: line) }

  func write(_ name: String, _ data: Data) { proxy?.write(folder: folder, name: name, data: data) }
}

/// Takes Theseus's calls, which arrive off the main thread, onto it.
final class RunnerService: NSObject, ExtensionRunnerProtocol {
  func load(folder: String, dylib: String, symbol: String, generation: Int, reply: @escaping @Sendable (Data?, String?) -> Void) {
    Task { @MainActor in
      do {
        reply(try JSONEncoder().encode(Runner.shared.load(folder: folder, dylib: dylib, symbol: symbol, generation: generation)), nil)
      } catch {
        reply(nil, String(describing: error))
      }
    }
  }

  func setFiles(folder: String, files: Data) {
    Task { @MainActor in
      let context = Runner.shared.context(for: folder)

      do {
        context.setFiles(try JSONDecoder().decode([String: Data].self, from: files))
      } catch {
        context.log("Theseus sent data files that do not decode: \(error)")
      }
    }
  }
}

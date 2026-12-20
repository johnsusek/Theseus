import Foundation
import TheseusCore

/// Theseus's connection to an app's own process, which its shell opened through the app's listener. It loads builds there as a runner
/// of the pool does, staging each in the app's build folder, the one folder the app's sandbox may read. The process belongs to the app
/// whose listener took the connection, whatever folder it names.
@MainActor
final class ProcessRunner: ArtifactRunner {
  let slot: Int
  let folder: URL
  private var connection: NSXPCConnection?
  /// The attachments last sent, so an unchanged list is not sent again.
  private var sentAttachments: Data?

  init(slot: Int, folder: URL, connection: NSXPCConnection) {
    self.slot = slot
    self.folder = folder
    self.connection = connection
  }

  var isConnected: Bool { connection != nil }

  private var proxy: AppShellProtocol? { connection?.remoteObjectProxy as? AppShellProtocol }

  /// An app has no project window, so it never gets one's state.
  func setWindow(id: String, snapshot: Data?) {}

  func setCapabilities(folder: URL, capabilities: Set<AppCapability>) {
    proxy?.setCapabilities(artifact: LocalArtifact.id(for: folder), capabilities: capabilities.map(\.rawValue).sorted())
  }

  /// The app's Dock tile shows `icns` from now on.
  func setIcon(_ icns: Data) { proxy?.setIcon(icns) }

  func setBuildProblem(_ text: String?) { proxy?.setBuildProblem(text: text) }

  func setFileChanges(folder: URL, changes: Data) { proxy?.setFileChanges(artifact: LocalArtifact.id(for: folder), changes: changes) }

  /// Sends an encoded `[TheseusAttachment]` unless it is the list sent last.
  func setAttachments(_ attachments: Data) {
    guard attachments != sentAttachments else { return }

    sentAttachments = attachments
    proxy?.setAttachments(artifact: LocalArtifact.id(for: folder), attachments: attachments)
  }

  func setVersions(_ items: [ShellMenuItem]) { send(items) { $0.setVersions($1) } }

  func setTriggers(_ items: [ShellMenuItem]) { send(items) { $0.setTriggers($1) } }

  func setTriggerRunning(_ running: Bool) { proxy?.setTriggerRunning(running) }

  private func send(_ items: [ShellMenuItem], _ call: (AppShellProtocol, Data) -> Void) {
    do {
      guard let proxy else { return }

      call(proxy, try JSONEncoder().encode(items))
    } catch {
      log.error("Menu items for \(self.folder.path, privacy: .public) not encoded: \(error.localizedDescription, privacy: .public)")
    }
  }

  func loadReport(folder: URL) async throws -> Data {
    let artifact = LocalArtifact.id(for: folder)
    let data = try await reply(within: .seconds(10)) { proxy, reply in proxy.loadReport(artifact: artifact, reply: reply) }
    guard data.count <= 1 << 20 else { throw ToolFailure("The load report is larger than 1 MB.") }

    return data
  }

  func load(folder: URL, dylib: URL, symbol: String, generation: Int, capabilities: Set<AppCapability>, drafts: Data?, prepare: () async throws -> Data) async throws -> RunnerContents {
    guard connection != nil else { throw CancellationError() }

    let files = try await prepare()
    let staged = AppBundle.buildFolder(for: AppBundle.id(of: folder)).appending(path: "\(generation)-\(UUID().uuidString).dylib")
    defer {
      do {
        try FileManager.default.removeItem(at: staged)
      } catch {
        log.error("Could not remove an app build copy: \(error.localizedDescription, privacy: .public)")
      }
    }

    try FileManager.default.createDirectory(at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: dylib, to: staged)

    let artifact = LocalArtifact.id(for: folder)
    let capabilityNames = capabilities.map(\.rawValue).sorted()
    let data = try await reply(within: .seconds(20)) { proxy, reply in
      proxy.load(artifact: artifact, dylib: staged.path, symbol: symbol, generation: generation, capabilities: capabilityNames, wipe: false, files: files, drafts: drafts, reply: reply)
    }
    guard data.count <= RunnerContents.replyLimit else { throw ToolFailure("The app declared too many tabs, lists or windows.") }

    let contents = try JSONDecoder().decode(RunnerContents.self, from: data)
    guard contents.isValid else { throw ToolFailure("The app declared invalid tabs, lists or windows.") }

    return contents
  }

  func act(_ action: RunnerAction, on scene: RunnerScene) async throws -> RunnerAnswer {
    let encoded = try JSONEncoder().encode(action)
    let data = try await reply(within: .seconds(10)) { proxy, reply in proxy.act(scene: scene.id, action: encoded, reply: reply) }
    guard data.count <= 32 << 20 else { throw ToolFailure("The app's reply is larger than 32 MB.") }

    return try JSONDecoder().decode(RunnerAnswer.self, from: data)
  }

  /// Tells the app that Theseus is quitting and waits up to a second for it to answer, so the message leaves before Theseus does.
  func quit() async {
    guard let connection else { return }

    let (stream, answered) = AsyncStream<Void>.makeStream()
    let proxy = connection.remoteObjectProxyWithErrorHandler { _ in answered.finish() } as? AppShellProtocol
    let deadline = Task {
      try await Task.sleep(for: .seconds(1))
      answered.finish()
    }

    proxy?.quit { answered.finish() }

    for await _ in stream {}

    deadline.cancel()
  }

  func stop() {
    connection?.invalidate()
    connection = nil
  }

  private func reply(within timeout: Duration, send: (_ proxy: AppShellProtocol, _ reply: @escaping @Sendable (Data?, String?) -> Void) -> Void) async throws -> Data {
    guard let connection else { throw ToolFailure("The app is not running.") }

    let (stream, result) = AsyncThrowingStream<Data, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let deadline = Task {
      try await Task.sleep(for: timeout)
      result.finish(throwing: ToolFailure("The app did not respond."))
    }
    defer { deadline.cancel() }

    guard let proxy = connection.remoteObjectProxyWithErrorHandler({ @Sendable error in result.finish(throwing: error) }) as? AppShellProtocol else {
      throw ToolFailure("The app is disconnected.")
    }

    send(proxy) { data, failure in
      guard let data else { return result.finish(throwing: ToolFailure(failure ?? "The app did not reply.")) }

      result.yield(data)
      result.finish()
    }

    var iterator = stream.makeAsyncIterator()
    guard let data = try await iterator.next() else { throw CancellationError() }

    return data
  }
}

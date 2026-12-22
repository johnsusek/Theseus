import Foundation
import TheseusCore

/// Theseus's connection to an applet's own process, which its shell opened through the applet's listener. It loads builds there as a runner
/// of the pool does, staging each in the applet's build folder, the one folder the applet's sandbox may read. The process belongs to the applet
/// whose listener took the connection, whatever folder it names.
@MainActor
final class ProcessRunner: AppletRunner {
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

  private var proxy: AppletShellProtocol? { connection?.remoteObjectProxy as? AppletShellProtocol }

  func setCapabilities(folder: URL, capabilities: Set<AppletCapability>) {
    connection?.post(.setCapabilities(applet: LocalArtifact.id(for: folder), capabilities: capabilities.forRunner))
  }

  /// The applet's Dock tile shows `icns` from now on.
  func setIcon(_ icns: Data) { proxy?.setIcon(icns) }

  func setBuildProblem(_ text: String?) { proxy?.setBuildProblem(text: text) }

  func setFileChanges(folder: URL, changes: Data) { connection?.post(.setFileChanges(applet: LocalArtifact.id(for: folder), changes: changes)) }

  /// Sends an encoded `[TheseusAttachment]` unless it is the list sent last.
  func setAttachments(_ attachments: Data) {
    guard attachments != sentAttachments else { return }

    sentAttachments = attachments
    proxy?.setAttachments(applet: LocalArtifact.id(for: folder), attachments: attachments)
  }

  func setVersions(_ items: [ShellMenuItem]) { send(items) { $0.setVersions($1) } }

  func setTriggers(_ items: [ShellMenuItem]) { send(items) { $0.setTriggers($1) } }

  func setTriggerRunning(_ running: Bool) { proxy?.setTriggerRunning(running) }

  private func send(_ items: [ShellMenuItem], _ call: (AppletShellProtocol, Data) -> Void) {
    do {
      guard let proxy else { return }

      call(proxy, try JSONEncoder().encode(items))
    } catch {
      log.error("Menu items for \(self.folder.path, privacy: .public) not encoded: \(error.localizedDescription, privacy: .public)")
    }
  }

  func loadReport(folder: URL) async throws -> Data { try await call(.loadReport(applet: LocalArtifact.id(for: folder))) }

  func load(folder: URL, dylib: URL, symbol: String, generation: Int, capabilities: Set<AppletCapability>, drafts: Data?, prepare: () async throws -> Data) async throws -> RunnerContents {
    guard connection != nil else { throw CancellationError() }

    let files = try await prepare()
    let staged = AppletBundle.buildFolder(for: AppletBundle.id(of: folder)).appending(path: "\(generation)-\(UUID().uuidString).dylib")
    defer {
      do {
        try FileManager.default.removeItem(at: staged)
      } catch {
        log.error("Could not remove an applet build copy: \(error.localizedDescription, privacy: .public)")
      }
    }

    try FileManager.default.createDirectory(at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: dylib, to: staged)

    let load = RunnerLoad(applet: LocalArtifact.id(for: folder), dylib: staged.path, symbol: symbol, generation: generation, capabilities: capabilities.forRunner, wipe: false, files: files, drafts: drafts)
    let contents = try JSONDecoder().decode(RunnerContents.self, from: await call(.load(load)))
    guard contents.isValid else { throw ToolFailure("The applet declared invalid tabs, lists or windows.") }

    return contents
  }

  func act(_ action: RunnerAction, on scene: RunnerScene) async throws -> RunnerAnswer {
    try JSONDecoder().decode(RunnerAnswer.self, from: await call(.act(scene: scene.id, action: action)))
  }

  /// Tells the applet that Theseus is quitting and waits up to a second for it to answer, so the message leaves before Theseus does.
  func quit() async {
    guard let connection else { return }

    let (stream, answered) = AsyncStream<Void>.makeStream()
    let proxy = connection.remoteObjectProxyWithErrorHandler { _ in answered.finish() } as? AppletShellProtocol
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

  private func call(_ call: RunnerCall) async throws -> Data {
    guard let connection else { throw ToolFailure("The applet is not running.") }

    return try await connection.reply(to: call, words: .applet)
  }
}

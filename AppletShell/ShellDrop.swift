import SwiftUI

/// Every applet window takes files dropped on it. The shell opens each one, which the drop lets the sandbox do, and hands the agent its
/// name and handle; the agent copies it into the applet's `attachments/`. Files that were refused are named in an alert on the window.
struct ShellDrop: ViewModifier {
  /// The agent refuses larger files too; checking first spares sending them.
  private static let maxBytes = 500 << 20

  @State private var refused: [String] = []

  func body(content: Content) -> some View {
    content
      .dropDestination(for: URL.self) { urls, _ in
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return false }

        Task { refused = await Self.importFiles(files) }
        return true
      }
      .alert(String(localized: .Shell.dropRefused), isPresented: Binding(get: { !refused.isEmpty }, set: { if !$0 { refused = [] } })) {
      } message: {
        Text(refused.joined(separator: "\n"))
      }
  }

  /// Imports the files one at a time, in the order dropped, and returns a line for each one refused.
  @MainActor
  static func importFiles(_ files: [URL]) async -> [String] {
    var refused: [String] = []

    for file in files {
      do {
        try await importFile(file)
      } catch {
        refused.append(String(localized: .Shell.dropFailure(name: file.lastPathComponent, reason: error.localizedDescription)))
      }
    }

    return refused
  }

  @MainActor
  private static func importFile(_ file: URL) async throws {
    let accessing = file.startAccessingSecurityScopedResource()
    defer { if accessing { file.stopAccessingSecurityScopedResource() } }

    let values = try file.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
    guard values.isDirectory != true else { throw RunnerFailure(description: String(localized: .Shell.dropFolder)) }
    guard values.fileSize ?? 0 <= maxBytes else { throw RunnerFailure(description: String(localized: .Shell.dropTooLarge(size: Int64(maxBytes).formatted(.byteCount(style: .file))))) }

    let handle = try FileHandle(forReadingFrom: file)
    defer {
      do {
        try handle.close()
      } catch {
        ShellConnection.shared.note("\(file.lastPathComponent) not closed: \(error)")
      }
    }

    let name = file.lastPathComponent

    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      let proxy = Runner.shared.host?.remoteObjectProxyWithErrorHandler { @Sendable error in continuation.resume(throwing: error) } as? AppletShellHostProtocol
      guard let proxy else { return continuation.resume(throwing: RunnerFailure(description: "Theseus is disconnected.")) }

      proxy.importAttachment(name: name, handle: handle) { _, failure in
        guard let failure else { return continuation.resume() }

        continuation.resume(throwing: RunnerFailure(description: failure))
      }
    }
  }
}

import AppKit
import MarkdownEngine
import TheseusCore

/// Loads a Markdown file's images. Remote images wait for `loadRemote`, because fetching one tells its host the user's address and when
/// the file was opened.
final class ViewerMarkdownImages: @unchecked Sendable {
  struct Provider: EmbeddedImageProvider {
    let images: ViewerMarkdownImages
    let revision: Int

    func image(for reference: EmbeddedImageRequest) -> NSImage? { images.image(at: reference.name) }
    func fingerprint() -> AnyHashable { revision }
  }

  private enum Entry {
    case loading, missing, blocked, ready(NSImage)
  }

  private let directory: URL
  private let onLoad: @MainActor @Sendable () -> Void
  private let lock = NSLock()
  private var entries: [URL: Entry] = [:]
  private var remoteAllowed = false

  init(file: URL, onLoad: @escaping @MainActor @Sendable () -> Void) {
    directory = file.deletingLastPathComponent()
    self.onLoad = onLoad
  }

  /// Whether the file shows remote images that wait for `loadRemote`.
  var hasBlockedRemote: Bool { lock.withLock { entries.values.contains { if case .blocked = $0 { true } else { false } } } }

  @MainActor
  func loadRemote() {
    lock.withLock {
      remoteAllowed = true
      entries = entries.filter { if case .blocked = $0.value { false } else { true } }
    }
    onLoad()
  }

  private func image(at source: String) -> NSImage? {
    guard let url = URL(string: source, relativeTo: directory)?.absoluteURL,
          let scheme = url.scheme?.lowercased(), ["file", "https", "http"].contains(scheme) else {
      log.error("Invalid Markdown image source \(source, privacy: .private)")
      return nil
    }

    let (entry, starts) = lock.withLock {
      let previous = entries[url]
      // A local image that was missing loads once it exists, such as one written after the file that shows it.
      let retries = if case .missing = previous { url.isFileURL && FileManager.default.fileExists(atPath: url.path) } else { false }
      guard previous == nil || retries else { return (previous, false) }

      let next: Entry = url.isFileURL || remoteAllowed ? .loading : .blocked
      entries[url] = next
      return (next, true)
    }

    if case .ready(let image) = entry { return image }

    if starts, case .loading = entry { Task { @MainActor [weak self] in await self?.load(url) } }

    return nil
  }

  @MainActor
  private func load(_ url: URL) async {
    do {
      let data: Data

      if url.isFileURL {
        data = try await Task.detached { try Data(contentsOf: url, options: .mappedIfSafe) }.value
      } else {
        let (body, response) = try await URLSession.shared.data(from: url)

        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
          throw URLError(.badServerResponse)
        }

        data = body
      }

      guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else {
        throw CocoaError(.fileReadCorruptFile)
      }

      lock.withLock { entries[url] = .ready(image) }
      onLoad()
    } catch {
      lock.withLock { entries[url] = .missing }
      log.error("Could not load Markdown image \(url.absoluteString, privacy: .private): \(error)")
    }
  }
}

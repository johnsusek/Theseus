import AppKit
import MarkdownEngine
import TheseusCore

final class ViewerMarkdownImages: @unchecked Sendable {
  struct Provider: EmbeddedImageProvider {
    let images: ViewerMarkdownImages
    let revision: Int

    func image(for reference: EmbeddedImageRequest) -> NSImage? { images.image(at: reference.name) }
    func fingerprint() -> AnyHashable { revision }
  }

  private enum Entry {
    case loading, missing, ready(NSImage)
  }

  private let directory: URL
  private let onLoad: @MainActor @Sendable () -> Void
  private let lock = NSLock()
  private var entries: [URL: Entry] = [:]

  init(file: URL, onLoad: @escaping @MainActor @Sendable () -> Void) {
    directory = file.deletingLastPathComponent()
    self.onLoad = onLoad
  }

  private func image(at source: String) -> NSImage? {
    guard let url = URL(string: source, relativeTo: directory)?.absoluteURL,
          let scheme = url.scheme?.lowercased(), ["file", "https", "http"].contains(scheme) else {
      log.error("Invalid Markdown image source \(source, privacy: .private)")
      return nil
    }

    let entry = lock.withLock {
      let previous = entries[url]
      if previous == nil { entries[url] = .loading }
      return previous
    }

    switch entry {
    case .ready(let image): return image
    case .loading, .missing: return nil
    case nil:
      Task { @MainActor [weak self] in await self?.load(url) }
      return nil
    }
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

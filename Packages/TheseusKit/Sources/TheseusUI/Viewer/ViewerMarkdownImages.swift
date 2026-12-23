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
    case loading, missing, blocked
    /// A local image keeps the stamp its file had when it was read.
    case ready(NSImage, FileStamp?)
  }

  private let directory: URL
  private let onLoad: @MainActor @Sendable () -> Void
  private let lock = NSLock()
  private var entries: [URL: Entry] = [:]
  private var remoteAllowed = false
  @MainActor private var checking: Task<Void, Never>?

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

    if case .ready(let image, _) = entry { return image }

    if starts, case .loading = entry { Task { @MainActor [weak self] in await self?.load(url) } }

    return nil
  }

  /// Loads again each local image whose file changed since it was read, and each missing one that now exists. Remote images stay as
  /// they loaded. Checks run one after another, so a second call sees what the first one loaded.
  @MainActor @discardableResult
  func recheck() -> Task<Void, Never> {
    let check = Task { [weak self, previous = checking] in
      await previous?.value
      await self?.reloadChanged()
    }
    checking = check
    return check
  }

  @MainActor
  private func reloadChanged() async {
    let known: [(url: URL, stamp: FileStamp?)] = lock.withLock {
      entries.compactMap { url, entry in
        guard url.isFileURL else { return nil }

        switch entry {
        case .ready(_, let stamp): return (url, stamp)
        case .missing: return (url, nil)
        case .loading, .blocked: return nil
        }
      }
    }
    let changed = await Task.detached { known.filter { FileStamp($0.url) != $0.stamp }.map(\.url) }.value
    var reloaded = false

    for url in changed {
      do {
        let file = try await Self.read(url)

        // A file caught half written does not decode: the image it had stays, with its old stamp, for the next check.
        guard let image = Self.image(from: file.data) else {
          log.error("Could not decode the changed Markdown image \(url.absoluteString, privacy: .private)")
          continue
        }

        lock.withLock { entries[url] = .ready(image, file.stamp) }
      } catch {
        let previous = lock.withLock { entries.updateValue(.missing, forKey: url) }
        log.error("Could not load Markdown image \(url.absoluteString, privacy: .private): \(error)")

        // A missing image that exists but still cannot be read, such as a folder, shows as it did.
        if case .missing = previous { continue }
      }

      reloaded = true
    }

    if reloaded { onLoad() }
  }

  @MainActor
  private func load(_ url: URL) async {
    do {
      let data: Data
      var stamp: FileStamp?

      if url.isFileURL {
        (stamp, data) = try await Self.read(url)
      } else {
        let (body, response) = try await URLSession.shared.data(from: url)

        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
          throw URLError(.badServerResponse)
        }

        data = body
      }

      guard let image = Self.image(from: data) else { throw CocoaError(.fileReadCorruptFile) }

      lock.withLock { entries[url] = .ready(image, stamp) }
      onLoad()
    } catch {
      lock.withLock { entries[url] = .missing }
      log.error("Could not load Markdown image \(url.absoluteString, privacy: .private): \(error)")
    }
  }

  /// The stamp is read first, so a write that lands during the read leaves it stale and the next check loads the file again.
  private static func read(_ url: URL) async throws -> (stamp: FileStamp?, data: Data) {
    try await Task.detached { (FileStamp(url), try Data(contentsOf: url, options: .mappedIfSafe)) }.value
  }

  @MainActor
  private static func image(from data: Data) -> NSImage? {
    guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }

    return image
  }
}

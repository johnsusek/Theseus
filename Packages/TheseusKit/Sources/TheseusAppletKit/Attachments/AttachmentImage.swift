import AppKit
import SwiftUI
import UniformTypeIdentifiers
#if SWIFT_PACKAGE
import TheseusCore
#endif

/// An attachment's picture, fit in a square `size` points wide, for the path a record holds. Theseus makes the thumbnail and the kit
/// keeps it, so a path shown twice is fetched once. A file that is no image shows its type's icon, and a path that names no attachment
/// a dashed square.
///
/// ```swift
/// AttachmentImage(item.photos.first ?? "", size: 120)
/// ```
public struct AttachmentImage: View {
  @Environment(\.theseus) private var theseus
  @Environment(\.displayScale) private var scale
  /// The thumbnail this view loaded, which the body reads so a finished load draws it.
  @State private var loaded: (key: String, image: NSImage)?
  private let path: String
  private let size: CGFloat

  /// Shows the attachment at `path`, such as `attachments/IMG_2031.heic`, in a square `size` points wide.
  public init(_ path: String, size: CGFloat = 64) {
    self.path = path
    self.size = size
  }

  public var body: some View {
    let attachment = theseus.attachments.first { $0.path == path }
    let pixels = min(Int(size * scale), 1024)
    let key = "\(path)|\(attachment?.added.timeIntervalSinceReferenceDate ?? 0)|\(pixels)"

    picture(attachment, loaded?.key == key ? loaded?.image : Thumbnails.shared.cached(key))
      .frame(width: size, height: size)
      .accessibilityLabel(attachment?.name ?? path)
      .help(attachment?.name ?? path)
      .task(id: key) {
        guard attachment?.isImage == true, Thumbnails.shared.cached(key) == nil else { return }

        do {
          if let image = try await Thumbnails.shared.load(key, path: path, pixels: pixels, from: theseus) { loaded = (key, image) }
        } catch is CancellationError {
        } catch {
          theseus.log("AttachmentImage of \(path) failed: \(error.localizedDescription)")
        }
      }
  }

  @ViewBuilder private func picture(_ attachment: TheseusAttachment?, _ image: NSImage?) -> some View {
    if let image {
      Image(nsImage: image).resizable().scaledToFit()
    } else if let attachment, !attachment.isImage {
      Image(nsImage: NSWorkspace.shared.icon(for: UTType(filenameExtension: URL(filePath: attachment.name).pathExtension) ?? .data)).resizable().scaledToFit()
    } else if attachment == nil {
      Image(systemName: "questionmark.square.dashed").resizable().scaledToFit().foregroundStyle(.tertiary)
    } else {
      Image(systemName: "photo").resizable().scaledToFit().foregroundStyle(.tertiary)
    }
  }
}

/// Thumbnails fetched from Theseus, kept by path, date added and pixel size. At most three requests run at once, started at least
/// 25 ms apart, so a long table of pictures stays inside the rate Theseus allows an applet.
@MainActor
final class Thumbnails {
  static let shared = Thumbnails()

  private static let spacing = Duration.milliseconds(25)
  private let cache = NSCache<NSString, NSImage>()
  private var running = 0
  private var waiting: [CheckedContinuation<Void, Never>] = []
  private var lastStart = ContinuousClock.now - .seconds(1)

  init() { cache.countLimit = 500 }

  func cached(_ key: String) -> NSImage? { cache.object(forKey: key as NSString) }

  /// Fetches and keeps the thumbnail, and returns it when one came back as an image.
  func load(_ key: String, path: String, pixels: Int, from theseus: TheseusContext) async throws -> NSImage? {
    await claim()
    defer { release() }
    try Task.checkCancellation()

    let pause = Self.spacing - lastStart.duration(to: .now)

    if pause > .zero { try await Task.sleep(for: pause) }

    lastStart = .now
    guard let image = NSImage(data: try await theseus.thumbnail(of: path, size: pixels)) else { return nil }

    cache.setObject(image, forKey: key as NSString)
    return image
  }

  private func claim() async {
    guard running >= 3 else {
      running += 1
      return
    }

    await withCheckedContinuation { waiting.append($0) }
  }

  /// Hands the slot to the next waiting load, or frees it.
  private func release() {
    guard !waiting.isEmpty else {
      running -= 1
      return
    }

    waiting.removeFirst().resume()
  }
}

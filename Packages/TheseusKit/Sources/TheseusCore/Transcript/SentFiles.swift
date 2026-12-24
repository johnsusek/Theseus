import ClaudeEngine
import ClaudeWorkspace
import Foundation

/// Where a file SendUserFile sent shows: drawn in the transcript, opened in the Viewer, or as a file card the user can drag out.
/// `display` is the call's own pick; left out, files the transcript or the Viewer can draw render and the rest attach.
public enum SentFileShowing: Equatable {
  /// An image drawn large in the transcript.
  case inline
  /// A page or document opened in the Viewer.
  case viewer(ViewerTarget)
  /// A file card the user can drag out or open.
  case card

  private static let images: Set = ["png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "bmp"]
  private static let pages: Set = ["html", "htm", "svg", "pdf"]
  private static let documents: Set = ["md", "markdown"]

  /// Where the file at `url` shows: `display` set to `render` draws it when its type allows, any other value makes it a card.
  public init(_ url: URL, display: String?) {
    let type = url.pathExtension.lowercased()
    let renders = display.map { $0 == "render" } ?? (Self.images.contains(type) || Self.pages.contains(type) || Self.documents.contains(type))

    if !renders {
      self = .card
    } else if Self.images.contains(type) {
      self = .inline
    } else if Self.pages.contains(type) {
      self = .viewer(.page(url.absoluteString))
    } else {
      self = .viewer(.file(url))
    }
  }

  /// Each file a finished SendUserFile call sent, resolved in `folder`, with where it shows.
  public static func files(of call: ToolCall, in folder: URL?) -> [(url: URL, showing: SentFileShowing)] {
    let display = call.input["display"]?.string

    return (call.input["files"]?.array ?? []).compactMap(\.string).map { path in
      let url = folder.map { FilePaths.resolve(path, in: $0) } ?? URL(filePath: path)
      return (url, SentFileShowing(url, display: display))
    }
  }
}

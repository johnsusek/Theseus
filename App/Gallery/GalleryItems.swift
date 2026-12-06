import ClaudeEngine
import Foundation
import UniformTypeIdentifiers

/// Something the Gallery collects from a conversation: an image a tool returned or a prompt attached, or a page or file the
/// transcript showed.
struct GalleryItem: Equatable, Identifiable {
  /// How it arrived, in the order Group by Source lists the sections.
  enum Source: Int, CaseIterable {
    case toolResult, attached, previewed, shown, sent
  }

  enum Kind: Int, CaseIterable {
    case image, file, page
  }

  /// A tool's or prompt's image has its transcript thumbnail's id.
  let id: String
  var source: Source
  var kind: Kind
  var name: String
  var turn: Int
  /// The transcript elements it shows in, best first.
  var anchors: [String]
  /// The main-thread call it came from, whose folded group row stands in for it.
  var call: String?
  /// The image a tool returned or a prompt attached.
  var image: Thumbnail?
  /// The page or file the transcript showed.
  var shown: ViewerItem?
}

/// How the Gallery sorts its items into sections.
enum GalleryGrouping: String, CaseIterable {
  case none, source, kind

  static let key = "GalleryGrouping"

  static var saved: GalleryGrouping {
    get { UserDefaults.standard.string(forKey: key).flatMap(GalleryGrouping.init) ?? .none }
    set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
  }
}

enum GalleryItems {
  /// Everything the Gallery shows, in conversation order: each turn's prompt images, then per call the pages and files it first
  /// showed and the images it returned. A `preview_start` call's picture shows as its page.
  static func collect(in transcript: Transcript, kept: [ViewerItem], folder: URL) -> [GalleryItem] {
    let shown = Dictionary(grouping: kept.filter(\.isFromClaude), by: \.call)
    var items: [GalleryItem] = []

    for turn in transcript.turns {
      if let prompt = turn.prompt { items += attached(prompt, id: "\(turn.id)/prompt", turn: turn.id) }

      for (index, item) in turn.items.enumerated() {
        switch item.content {
        case .prompt(let blocks, _, _):
          items += attached(blocks, id: "\(turn.id)/\(index)", turn: turn.id)
        case .toolCall(let callId):
          guard let call = transcript.toolCall(callId) else { continue }

          items += (shown[callId] ?? []).map { fromClaude($0, call: call, turn: turn.id, folder: folder) }

          if call.name == previewToolName { continue }

          let names = phraseNames(call.name, input: call.input)
          let target = toolTarget(call.name, input: call.input)
          let name = target.isEmpty ? toolPhrase(for: names.count == 1 ? names[0] : call.name).past : target

          for (index, block) in (call.result ?? []).enumerated() {
            guard case .image(.base64(let data, _)) = block else { continue }

            let image = Thumbnail(id: "\(callId)/\(index)", data: data)
            items.append(GalleryItem(id: image.id, source: .toolResult, kind: .image, name: name, turn: turn.id, anchors: [callId], call: callId, image: image))
          }
        default:
          break
        }
      }
    }

    return items
  }

  /// A prompt's images, with the ids its bubble's thumbnails have.
  private static func attached(_ blocks: [ContentBlock], id: String, turn: Int) -> [GalleryItem] {
    blocks.enumerated().compactMap { index, block in
      guard case .image(.base64(let data, _)) = block else { return nil }

      let image = Thumbnail(id: "\(id)/\(index)", data: data)
      return GalleryItem(id: image.id, source: .attached, kind: .image, name: String(localized: .galleryAttachedImage), turn: turn, anchors: [id], image: image)
    }
  }

  /// A page or file the transcript showed, placed at the element that shows it: a page's card, a sent file's own line.
  private static func fromClaude(_ item: ViewerItem, call: ToolCall, turn: Int, folder: URL) -> GalleryItem {
    let isImage = item.kind == .file && UTType(filenameExtension: URL(filePath: item.address).pathExtension)?.conforms(to: .image) == true
    let kind: GalleryItem.Kind = item.kind == .page ? .page : (isImage ? .image : .file)
    let files = (call.input["files"]?.array ?? []).compactMap(\.string).map { FilePaths.resolve($0, in: folder).path }

    switch item.origin {
    case .preview:
      return GalleryItem(id: item.id, source: .previewed, kind: kind, name: item.label, turn: turn, anchors: ["\(call.id)/page", call.id], call: call.id, shown: item)
    case .sendFile:
      let line = files.firstIndex(of: item.address).map { ["\(call.id)/\($0)"] } ?? []
      return GalleryItem(id: item.id, source: .sent, kind: kind, name: item.label, turn: turn, anchors: line + [call.id], call: call.id, shown: item)
    default:
      return GalleryItem(id: item.id, source: .shown, kind: kind, name: item.label, turn: turn, anchors: [call.id], call: call.id, shown: item)
    }
  }
}

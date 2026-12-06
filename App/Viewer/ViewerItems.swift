import ClaudeEngine
import Foundation

/// A page or file in a conversation's Viewer by its id, where it last was and its title, as the Viewer keeps it with the conversation.
struct ViewerEntry: Codable, Equatable {
  var id: String
  /// A page's address, or a file's path.
  var address: String
  var title = ""
}

/// Something a conversation's Viewer shows: a page, one per site, or a file, one per path.
struct ViewerItem: Equatable, Identifiable {
  enum Kind: Equatable {
    case page, file
  }

  /// What showed it: a `preview_start`, `show_file` or SendUserFile call, Claude's other browser tools, or the user.
  enum Origin {
    case preview, showFile, sendFile, browser, opened

    /// The start page lists what the transcript showed under From Claude.
    var isFromClaude: Bool { [.preview, .showFile, .sendFile].contains(self) }

    /// The SF Symbol before the name of an item from Claude on the start page.
    var symbol: String? {
      switch self {
      case .preview: "play"
      case .showFile: "eye"
      case .sendFile: "paperplane"
      case .browser, .opened: nil
      }
    }
  }

  let id: String
  var kind: Kind
  var origin: Origin
  /// A page's address as last loaded, or a file's path.
  var address: String
  /// A page's title. A file goes by its name.
  var title = ""
  /// The turn that first showed it.
  var turn: Int?
  /// The main-thread call that first showed it: the Agent call for a subagent's.
  var call: String?
  /// The picture of the page its `preview_start` call returned.
  var picture: Thumbnail?

  var isFromClaude: Bool { origin.isFromClaude }

  var entry: ViewerEntry { ViewerEntry(id: id, address: address, title: title) }

  /// A page's site, or a file page's name.
  private var site: String {
    guard let url = URL(string: address) else { return address }

    return url.isFileURL ? url.lastPathComponent : [url.host(), url.port.map(String.init)].compactMap(\.self).joined(separator: ":")
  }

  /// A tab's title and the line under a thumbnail: a page's title or site, a file's name.
  var label: String {
    if kind == .file { return URL(filePath: address).lastPathComponent }

    return title.isEmpty ? site : title
  }
}

/// Which items a conversation's Viewer keeps for its start page, and how their ids are made.
enum ViewerItems {
  static let showFileToolName = "mcp__theseus__show_file"
  static let sendFileToolName = "SendUserFile"

  /// What makes two addresses one page: the host and port of a site, or the path of a file page. A blank page has none.
  static func pageId(_ url: URL) -> String? {
    if url.isFileURL { return "page:" + url.standardizedFileURL.path }

    guard let host = url.host()?.lowercased(), !host.isEmpty else { return nil }

    return "page:" + (url.port.map { "\(host):\($0)" } ?? host)
  }

  static func fileId(_ url: URL) -> String { "file:" + url.standardizedFileURL.path }

  static func kind(of id: String) -> ViewerItem.Kind { id.hasPrefix("file:") ? .file : .page }

  /// The items a conversation keeps: the pages and files the user opened, then the pages its `preview_start` calls loaded and the
  /// files `show_file` and SendUserFile showed, in the order they first appeared. A page or file shown again keeps its place and its
  /// first turn, takes the transcript's origin over the user's, and a page takes the later address, title and picture. Relative
  /// paths resolve in `folder`.
  static func kept(in transcript: Transcript, opened: [ViewerEntry], folder: URL) -> [ViewerItem] {
    var items: [ViewerItem] = []
    var places: [String: Int] = [:]
    var turns: [String: Int] = [:]

    for turn in transcript.turns {
      for id in turn.toolCallIds { turns[id] = turn.id }
    }

    func add(_ item: ViewerItem) {
      guard let place = places[item.id] else {
        places[item.id] = items.count
        items.append(item)
        return
      }

      items[place].turn = items[place].turn ?? item.turn
      items[place].call = items[place].call ?? item.call
      items[place].address = item.address
      items[place].picture = item.picture ?? items[place].picture

      if !item.title.isEmpty { items[place].title = item.title }

      if item.isFromClaude, !items[place].isFromClaude { items[place].origin = item.origin }
    }

    /// A subagent's call shows in the transcript as the Agent call that started it.
    func mainCall(of call: ToolCall) -> ToolCall {
      var call = call

      while turns[call.id] == nil, let parent = call.parentToolUseId.flatMap(transcript.toolCall) { call = parent }

      return call
    }

    for entry in opened { add(ViewerItem(id: entry.id, kind: kind(of: entry.id), origin: .opened, address: entry.address, title: entry.title)) }

    for call in transcript.toolCalls where call.status == .completed && [previewToolName, showFileToolName, sendFileToolName].contains(call.name) {
      let main = mainCall(of: call).id
      let turn = turns[main]

      switch call.name {
      case previewToolName:
        if let page = PageCard(id: call.id, call: call), let id = URL(string: page.address).flatMap(pageId) {
          add(ViewerItem(id: id, kind: .page, origin: .preview, address: page.address, turn: turn, call: main, picture: page.thumbnail))
        }
      case showFileToolName:
        if let path = call.input["path"]?.string { add(file(path, in: folder, origin: .showFile, turn: turn, call: main)) }
      default:
        for path in (call.input["files"]?.array ?? []).compactMap(\.string) { add(file(path, in: folder, origin: .sendFile, turn: turn, call: main)) }
      }
    }

    return items
  }

  private static func file(_ path: String, in folder: URL, origin: ViewerItem.Origin, turn: Int?, call: String) -> ViewerItem {
    let url = FilePaths.resolve(path, in: folder)

    return ViewerItem(id: fileId(url), kind: .file, origin: origin, address: url.path, turn: turn, call: call)
  }
}

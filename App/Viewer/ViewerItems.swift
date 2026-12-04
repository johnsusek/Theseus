import ClaudeEngine
import Foundation

/// A page the user opened in the Viewer, kept with the conversation.
struct OpenedPage: Codable, Equatable {
  var address: String
  var title: String
}

/// Something a conversation's Viewer lists: a page, one per site, or a file, one per path.
struct ViewerItem: Equatable, Identifiable {
  enum Kind: Equatable {
    case page, file
  }

  /// Its group in the list, in this order: web pages, then files and pages of files.
  enum Group: CaseIterable {
    case remote, local
  }

  /// What showed it: a `preview_start`, `show_file` or SendUserFile call, Claude's other browser tools, the user opening a page,
  /// or the user picking a file in the file browser.
  enum Origin {
    case preview, showFile, sendFile, browser, opened, browsed

    /// What the conversation showed is pinned: it comes from the transcript, leads its group and can't be removed. Everything else
    /// lasts while its page is live, until the user removes it, or until another file is browsed.
    var isPinned: Bool { [.preview, .showFile, .sendFile].contains(self) }

    /// The SF Symbol before a pinned item's name in the grid.
    var symbol: String? {
      switch self {
      case .preview: "play"
      case .showFile: "eye"
      case .sendFile: "paperplane"
      case .browser, .opened, .browsed: nil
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
  /// The picture of the page its `preview_start` call returned.
  var picture: Thumbnail?

  var isPinned: Bool { origin.isPinned }

  var group: Group { kind == .file || URL(string: address)?.isFileURL == true ? .local : .remote }

  /// A page's site, or a file page's name.
  private var site: String {
    guard let url = URL(string: address) else { return address }

    return url.isFileURL ? url.lastPathComponent : [url.host(), url.port.map(String.init)].compactMap(\.self).joined(separator: ":")
  }

  /// The one line under a thumbnail: a page's title or site, a file's name.
  var label: String {
    if kind == .file { return URL(filePath: address).lastPathComponent }

    return title.isEmpty ? site : title
  }

  /// The second line of a card: a page's site, a file's folder.
  var place: String { kind == .file ? URL(filePath: address).deletingLastPathComponent().lastPathComponent : site }
}

/// Which items a conversation's Viewer has, and in what order.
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

  /// The items a conversation keeps: the pages the user opened, then the pages its `preview_start` calls loaded and the files
  /// `show_file` and SendUserFile showed, in the order they first appeared. A page or file shown again keeps its place and its first
  /// turn, and a page takes the later address, title and picture. Relative paths resolve in `folder`.
  static func kept(in transcript: Transcript, opened: [OpenedPage], folder: URL) -> [ViewerItem] {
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
      items[place].address = item.address
      items[place].picture = item.picture ?? items[place].picture

      if !item.title.isEmpty { items[place].title = item.title }

      if item.isPinned, !items[place].isPinned { items[place].origin = item.origin }
    }


    /// A subagent's call belongs to the turn of the Agent call that started it.
    func turn(of call: ToolCall) -> Int? {
      var call = call

      while turns[call.id] == nil, let parent = call.parentToolUseId.flatMap(transcript.toolCall) { call = parent }

      return turns[call.id]
    }

    for page in opened {
      if let id = URL(string: page.address).flatMap(pageId) { add(ViewerItem(id: id, kind: .page, origin: .opened, address: page.address, title: page.title)) }
    }

    for call in transcript.toolCalls where call.status == .completed && [previewToolName, showFileToolName, sendFileToolName].contains(call.name) {
      let turn = turn(of: call)

      switch call.name {
      case previewToolName:
        if let page = PageCard(id: call.id, call: call), let id = URL(string: page.address).flatMap(pageId) {
          add(ViewerItem(id: id, kind: .page, origin: .preview, address: page.address, turn: turn, picture: page.thumbnail))
        }
      case showFileToolName:
        if let path = call.input["path"]?.string { add(file(path, in: folder, origin: .showFile, turn: turn)) }
      default:
        for path in (call.input["files"]?.array ?? []).compactMap(\.string) { add(file(path, in: folder, origin: .sendFile, turn: turn)) }
      }
    }

    return items
  }

  private static func file(_ path: String, in folder: URL, origin: ViewerItem.Origin, turn: Int?) -> ViewerItem {
    let url = FilePaths.resolve(path, in: folder)

    return ViewerItem(id: fileId(url), kind: .file, origin: origin, address: url.path, turn: turn)
  }

  /// The Viewer's list: web pages, then files, each pinned items first. Within each run what was listed keeps its place and takes its
  /// newer values, anything new goes to the end, and what is neither kept nor passing any longer leaves. A kept item wins over a
  /// passing one of the same id, so a pinned item stays pinned.
  static func listed(_ current: [ViewerItem], kept: [ViewerItem], passing: [ViewerItem]) -> [ViewerItem] {
    var latest: [String: ViewerItem] = [:]
    var listed: [ViewerItem] = []
    var ids: Set<String> = []

    for item in passing + kept { latest[item.id] = item }

    for id in current.map(\.id) + kept.map(\.id) + passing.map(\.id) {
      guard let item = latest[id], ids.insert(id).inserted else { continue }

      listed.append(item)
    }

    return ViewerItem.Group.allCases.flatMap { group in [true, false].flatMap { pinned in listed.filter { $0.group == group && $0.isPinned == pinned } } }
  }

  /// The item to select once `id` has left the list: the one that took its place, or the last.
  static func neighbor(of id: String, in old: [ViewerItem], now items: [ViewerItem]) -> String? {
    guard let place = old.firstIndex(where: { $0.id == id }), !items.isEmpty else { return items.last?.id }

    let later = old[place...].lazy.compactMap { item in items.first { $0.id == item.id } }.first

    return (later ?? old[..<place].reversed().lazy.compactMap { item in items.first { $0.id == item.id } }.first ?? items[items.count - 1]).id
  }
}

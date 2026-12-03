import ClaudeEngine
import Foundation

/// A page the user opened in the Viewer, kept with the conversation.
struct OpenedPage: Codable, Equatable {
  var address: String
  var title: String
  /// The last tool call that could show something before the page was opened, which places the page among the conversation's items.
  /// Nil for a page opened before any.
  var after: String?
}

/// Something a conversation's Viewer lists: a page, one per site, or a file, one per path.
struct ViewerItem: Equatable, Identifiable {
  enum Kind: Equatable {
    case page, file
  }

  /// Who showed it. The conversation's and the user's are kept; a passing one lasts while its page is live, or until another file is browsed.
  enum Source: Equatable {
    case conversation, user, passing
  }

  let id: String
  var kind: Kind
  var source: Source
  /// A page's address as last loaded, or a file's path.
  var address: String
  /// A page's title. A file goes by its name.
  var title = ""
  /// The turn that first showed it.
  var turn: Int?
  /// The picture of the page its `preview_start` call returned.
  var picture: Thumbnail?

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

  /// The items a conversation keeps, in the order they first appeared: the pages its `preview_start` calls loaded, the files
  /// `show_file` and SendUserFile showed, and the pages the user opened. A page or file shown again keeps its place and its first
  /// turn, and a page takes the later address, title and picture. Relative paths resolve in `folder`.
  static func kept(in transcript: Transcript, opened: [OpenedPage], folder: URL) -> [ViewerItem] {
    var items: [ViewerItem] = []
    var places: [String: Int] = [:]
    var turns: [String: Int] = [:]
    var anchors: Set<String> = []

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

      if item.source == .conversation { items[place].source = .conversation }
    }

    func addOpened(_ pages: [OpenedPage]) {
      for page in pages {
        guard let id = URL(string: page.address).flatMap(pageId) else { continue }

        add(ViewerItem(id: id, kind: .page, source: .user, address: page.address, title: page.title))
      }
    }

    /// A subagent's call belongs to the turn of the Agent call that started it.
    func turn(of call: ToolCall) -> Int? {
      var call = call

      while turns[call.id] == nil, let parent = call.parentToolUseId.flatMap(transcript.toolCall) { call = parent }

      return turns[call.id]
    }

    addOpened(opened.filter { $0.after == nil })

    for call in transcript.toolCalls where [previewToolName, showFileToolName, sendFileToolName].contains(call.name) {
      anchors.insert(call.id)

      if call.status == .completed {
        let turn = turn(of: call)

        switch call.name {
        case previewToolName:
          if let page = PageCard(id: call.id, call: call), let id = URL(string: page.address).flatMap(pageId) {
            add(ViewerItem(id: id, kind: .page, source: .conversation, address: page.address, turn: turn, picture: page.thumbnail))
          }
        case showFileToolName:
          if let path = call.input["path"]?.string { add(file(path, in: folder, turn: turn)) }
        default:
          for path in (call.input["files"]?.array ?? []).compactMap(\.string) { add(file(path, in: folder, turn: turn)) }
        }
      }

      addOpened(opened.filter { $0.after == call.id })
    }

    // A page whose call the transcript no longer has still belongs to the conversation.
    addOpened(opened.filter { $0.after.map { !anchors.contains($0) } ?? false })
    return items
  }

  private static func file(_ path: String, in folder: URL, turn: Int?) -> ViewerItem {
    let url = FilePaths.resolve(path, in: folder)

    return ViewerItem(id: fileId(url), kind: .file, source: .conversation, address: url.path, turn: turn)
  }

  /// The id of the last call in the transcript that could show something, which is where a page opened now goes.
  static func lastAnchor(in transcript: Transcript) -> String? {
    transcript.toolCalls.last { [previewToolName, showFileToolName, sendFileToolName].contains($0.name) }?.id
  }

  /// The Viewer's list: the kept items, then the passing ones. Within each group what was listed keeps its place and takes its newer
  /// values, anything new goes to the end, and what is neither kept nor passing any longer leaves. A kept item wins over a passing one
  /// of the same id, which moves it into the kept group.
  static func listed(_ current: [ViewerItem], kept: [ViewerItem], passing: [ViewerItem]) -> [ViewerItem] {
    var latest: [String: ViewerItem] = [:]
    var listed: [ViewerItem] = []
    var ids: Set<String> = []

    for item in passing + kept { latest[item.id] = item }

    for id in current.map(\.id) + kept.map(\.id) + passing.map(\.id) {
      guard let item = latest[id], ids.insert(id).inserted else { continue }

      listed.append(item)
    }

    return listed.filter { $0.source != .passing } + listed.filter { $0.source == .passing }
  }

  /// The item to select once `id` has left the list: the one that took its place, or the last.
  static func neighbor(of id: String, in old: [ViewerItem], now items: [ViewerItem]) -> String? {
    guard let place = old.firstIndex(where: { $0.id == id }), !items.isEmpty else { return items.last?.id }

    let later = old[place...].lazy.compactMap { item in items.first { $0.id == item.id } }.first

    return (later ?? old[..<place].reversed().lazy.compactMap { item in items.first { $0.id == item.id } }.first ?? items[items.count - 1]).id
  }
}

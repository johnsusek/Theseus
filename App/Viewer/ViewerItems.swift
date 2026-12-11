import ClaudeEngine
import ClaudeWorkspace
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

  /// What showed it: a `preview_start`, `show_file` or SendUserFile call, a link in a reply, Claude's other browser tools, the user,
  /// another conversation's tab, or a launch.json server.
  enum Origin {
    case preview, showFile, sendFile, linked, browser, opened, elsewhere, server

    /// The start page lists what the transcript showed under From Claude.
    var isFromClaude: Bool { [.preview, .showFile, .sendFile].contains(self) }

    /// The SF Symbol before the name of an item from Claude on the start page.
    var symbol: String? {
      switch self {
      case .preview: "play"
      case .showFile: "eye"
      case .sendFile: "paperplane"
      default: nil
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

/// An image a tool call returned or a prompt attached, which the start page lists by its kind and Quick Look shows.
struct ViewerImage: Equatable, Identifiable {
  var thumbnail: Thumbnail
  var name: String
  var isAttached: Bool

  /// The transcript thumbnail's id.
  var id: String { thumbnail.id }
}

/// A launch.json server the start page lists by its configuration's name, which a double click starts or opens.
struct ViewerServer: Equatable {
  var name: String
  /// Where the running server answers, or where its configuration says it will.
  var address: String
  var isRunning: Bool

  /// The server's page, whose picture its icon shows.
  var item: ViewerItem {
    ViewerItem(id: URL(string: address).flatMap(ViewerItems.pageId) ?? "server:" + name, kind: .page, origin: .server, address: address, title: name)
  }
}

/// What the start page lists: what the conversation keeps, the project's servers, the tabs open in its other conversations, and the
/// images.
struct ViewerHomeContent: Equatable {
  var kept: [ViewerItem] = []
  var servers: [ViewerServer] = []
  var elsewhere: [ViewerItem] = []
  var images: [ViewerImage] = []
}

/// What a conversation asks its Viewer to show.
enum ViewerTarget: Equatable {
  /// A page, by an address or a file path.
  case page(String)
  /// A file, scrolled to a line when one is given.
  case file(URL, line: Int? = nil)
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
  /// files `show_file` and SendUserFile showed, in the order they first appeared, then the files and folders its replies link to that
  /// `exists` finds. A page or file shown again keeps its place and its first turn, takes the transcript's origin over the user's and
  /// a call's over a link's, and a page takes the later address, title and picture. Relative paths resolve in `folder`.
  static func kept(in transcript: Transcript, opened: [ViewerEntry], folder: URL, exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> [ViewerItem] {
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

      if items[place].origin == .opened || item.isFromClaude && !items[place].isFromClaude { items[place].origin = item.origin }
    }

    /// A subagent's call belongs to the turn of the Agent call that started it.
    func turn(of call: ToolCall) -> Int? {
      var call = call

      while turns[call.id] == nil, let parent = call.parentToolUseId.flatMap(transcript.toolCall) { call = parent }

      return turns[call.id]
    }

    for entry in opened { add(ViewerItem(id: entry.id, kind: kind(of: entry.id), origin: .opened, address: entry.address, title: entry.title)) }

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

    for turn in transcript.turns {
      for item in turn.items {
        guard case .text(let text) = item.content else { continue }

        for url in linkedFiles(in: text, folder: folder) where exists(url) {
          add(ViewerItem(id: fileId(url), kind: .file, origin: .linked, address: url.path, turn: turn.id))
        }
      }
    }

    return items
  }

  /// The files and folders a reply points at, in order: markdown links to paths, and code spans that are absolute or `~` paths.
  static func linkedFiles(in text: String, folder: URL) -> [URL] {
    text.matches(of: /\]\(<?([^)\s>]+)>?\)|`(~?\/[^`\s]+)`/).compactMap { match in
      (match.1 ?? match.2).flatMap { FilePaths.target(ofLink: String($0), in: folder) }
    }
  }

  /// A file was renamed: what the user opened under its old id takes `entry`, the new path's, in its place among `opened` and `kept`.
  /// When the transcript showed the file too, or the new path is kept already, the old entry goes and nothing takes its place.
  static func rename(_ old: String, to entry: ViewerEntry, opened: inout [ViewerEntry], kept: inout [ViewerItem]) {
    let place = kept.firstIndex { $0.id == old && $0.origin == .opened }

    if let place, let opening = opened.firstIndex(where: { $0.id == old }), !kept.contains(where: { $0.id == entry.id }) {
      opened[opening] = entry
      kept[place] = ViewerItem(id: entry.id, kind: kind(of: entry.id), origin: .opened, address: entry.address, title: entry.title)
      return
    }

    opened.removeAll { $0.id == old }

    if let place { kept.remove(at: place) }
  }

  /// The images in a transcript's main thread, in order: each turn's prompt images, and each call's returned images. A
  /// `preview_start` call's picture is its page's.
  static func images(in transcript: Transcript) -> [ViewerImage] {
    var images: [ViewerImage] = []

    func add(_ blocks: [ContentBlock], id: String, name: String, isAttached: Bool) {
      for (index, block) in blocks.enumerated() {
        guard case .image(.base64(let data, _)) = block else { continue }

        images.append(ViewerImage(thumbnail: Thumbnail(id: "\(id)/\(index)", data: data), name: name, isAttached: isAttached))
      }
    }

    let attached = String(localized: .viewerHomeAttachedImage)

    for turn in transcript.turns {
      if let prompt = turn.prompt { add(prompt, id: "\(turn.id)/prompt", name: attached, isAttached: true) }

      for (index, item) in turn.items.enumerated() {
        switch item.content {
        case .prompt(let blocks, _, _):
          add(blocks, id: "\(turn.id)/\(index)", name: attached, isAttached: true)
        case .toolCall(let id):
          guard let call = transcript.toolCall(id), call.name != previewToolName, let result = call.result else { continue }
          guard result.contains(where: { if case .image = $0 { true } else { false } }) else { continue }

          let names = phraseNames(call.name, input: call.input)
          let target = toolTarget(call.name, input: call.input)
          add(result, id: id, name: target.isEmpty ? toolSummary(names.map { ($0, "") }) : target, isAttached: false)
        default:
          break
        }
      }
    }

    return images
  }

  private static func file(_ path: String, in folder: URL, origin: ViewerItem.Origin, turn: Int?) -> ViewerItem {
    let url = FilePaths.resolve(path, in: folder)

    return ViewerItem(id: fileId(url), kind: .file, origin: origin, address: url.path, turn: turn)
  }
}

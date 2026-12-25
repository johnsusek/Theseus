import ClaudeEngine
import ClaudeWorkspace
import Foundation

/// A page or file in a conversation's Viewer by its id, where it last was and its title, as the Viewer keeps it with the conversation.
public struct ViewerEntry: Codable, Equatable, Sendable {
  /// The item's id, as ``ViewerItems`` makes it.
  public var id: String
  /// A page's address, or a file's path.
  public var address: String
  public var title = ""

  public init(id: String, address: String, title: String = "") {
    self.id = id
    self.address = address
    self.title = title
  }

  /// A pinned tab's entry, its id told by its address.
  public init?(tab link: ItemLink) {
    guard link.kind == .tab, let id = ViewerItems.id(ofAddress: link.key) else { return nil }

    self.init(id: id, address: link.key, title: link.title)
  }
}

extension ItemLink {
  /// The link that pins a tab in `project`, nil when the tab's id does not follow from its address, as for a page with no site. A
  /// file's key is the path its id was made from, and a file page's address takes that path, so the key gives back the id as written.
  public static func tab(_ entry: ViewerEntry, project: URL) -> ItemLink? {
    var key = entry.address

    if entry.id.hasPrefix("file:") { key = String(entry.id.dropFirst("file:".count)) }

    if entry.id.hasPrefix("page:/"), var parts = URLComponents(string: entry.address), parts.scheme == "file" {
      parts.path = String(entry.id.dropFirst("page:".count))
      key = parts.string ?? key
    }

    guard ViewerItems.id(ofAddress: key) == entry.id else { return nil }

    return ItemLink(.tab, project: project, key: key, title: entry.title)
  }
}

/// Something a conversation's Viewer shows: a page, one per site, or a file, one per path.
public struct ViewerItem: Equatable, Identifiable {
  /// What shows the item, told by its address.
  public enum Kind: Equatable, Sendable {
    /// A web page, by any address a web view loads, or none while blank.
    case web
    /// A page an artifact serves at an `artifact://` address, in a web view.
    case webArtifact
    /// An applet's tab, at a `mount://` address.
    case applet
    /// A mod's pane, at a `mod://` address.
    case mod
    /// A file, by its path.
    case file

    /// A page's kind, by its address's scheme.
    public init(pageAddress: String) {
      switch URLComponents(string: pageAddress)?.scheme {
      case Library.Item.scheme: self = .webArtifact
      case MountAddress.scheme: self = .applet
      case ModAddress.scheme: self = .mod
      default: self = .web
      }
    }

    /// The address resolves only inside the app, so its tab offers no address field.
    public var isInternal: Bool { [.webArtifact, .applet, .mod].contains(self) }

    /// Whether the address opens in the user's browser; only a web page's does.
    public var canOpenInBrowser: Bool { self == .web }

    /// The symbol that stands for an item with no picture.
    public var symbolName: String {
      switch self {
      case .web, .webArtifact: "globe"
      case .applet, .mod: "puzzlepiece.extension"
      case .file: "doc"
      }
    }
  }

  /// What showed it: a `preview_start`, `show_file` or SendUserFile call, a link in a reply, Claude's other browser tools, the user,
  /// or a launch.json server.
  public enum Origin {
    case preview, showFile, sendFile, linked, browser, opened, server

    /// What the transcript showed, which outranks a link or the user's opening.
    public var isFromClaude: Bool { [.preview, .showFile, .sendFile].contains(self) }
  }

  /// A page's `page:` id or a file's `file:` id, as ``ViewerItems`` makes them.
  public let id: String
  /// What showed it.
  public var origin: Origin
  /// A page's address as last loaded, or a file's path.
  public var address: String
  /// A page's title. A file goes by its name.
  public var title = ""
  /// The session of the conversation that first showed it, and the turn there.
  public var session: String?
  public var turn: Int?
  /// The picture of the page its `preview_start` call returned.
  public var picture: Thumbnail?

  /// Whether the transcript showed it, as its origin says.
  public var isFromClaude: Bool { origin.isFromClaude }

  /// A file's id starts `file:`, and a page's kind follows its address.
  public var kind: Kind { id.hasPrefix("file:") ? .file : Kind(pageAddress: address) }

  /// A file's location, nil for a page.
  public var fileURL: URL? { kind == .file ? URL(filePath: address) : nil }

  /// The entry that keeps the item with the conversation.
  public var entry: ViewerEntry { ViewerEntry(id: id, address: address, title: title) }

  /// A page's site, or a file page's name.
  private var site: String {
    guard let url = URL(string: address) else { return address }

    return url.isFileURL ? url.lastPathComponent : [url.host(), url.port.map(String.init)].compactMap(\.self).joined(separator: ":")
  }

  /// A tab's title and the line under a thumbnail: a page's title or site, a file's name.
  public var label: String {
    if kind == .file { return URL(filePath: address).lastPathComponent }

    return title.isEmpty ? site : title
  }

  public init(id: String, origin: Origin, address: String, title: String = "", session: String? = nil, turn: Int? = nil, picture: Thumbnail? = nil) {
    self.id = id
    self.origin = origin
    self.address = address
    self.title = title
    self.session = session
    self.turn = turn
    self.picture = picture
  }
}

/// A launch.json server the start page lists by its configuration's name, which a double click starts or opens.
public struct ViewerServer: Equatable {
  /// The configuration's name.
  public var name: String
  /// Where the running server answers, or where its configuration says it will.
  public var address: String
  /// Whether the server is up.
  public var isRunning: Bool

  /// The server's page, whose picture its icon shows.
  public var item: ViewerItem {
    ViewerItem(id: URL(string: address).flatMap(ViewerItems.pageId) ?? "server:" + name, origin: .server, address: address, title: name)
  }

  public init(name: String, address: String, isRunning: Bool) {
    self.name = name
    self.address = address
    self.isRunning = isRunning
  }
}

/// A bookmarked file, library item, trigger, server or task the start page lists.
public struct ViewerBookmark: Equatable {
  /// What the bookmark opens.
  public var link: ItemLink
  /// A bookmarked server's page and state, for its icon.
  public var server: ViewerServer?

  public init(link: ItemLink, server: ViewerServer? = nil) {
    self.link = link
    self.server = server
  }
}

/// What the start page lists: the conversation's mod panes, the project's bookmarks and the project's other servers.
public struct ViewerHomeContent: Equatable {
  /// The conversation's mod panes.
  public var mods: [ViewerItem] = []
  /// The project's bookmarks.
  public var bookmarked: [ViewerBookmark] = []
  /// The project's servers that are not bookmarked.
  public var servers: [ViewerServer] = []

  public init(mods: [ViewerItem] = [], bookmarked: [ViewerBookmark] = [], servers: [ViewerServer] = []) {
    self.mods = mods
    self.bookmarked = bookmarked
    self.servers = servers
  }
}

/// A conversation's transcript, with its session's id and the folder its relative paths resolve in.
public struct ViewerTranscript {
  public var session: String
  public var transcript: Transcript
  public var folder: URL

  public init(session: String, transcript: Transcript, folder: URL) {
    self.session = session
    self.transcript = transcript
    self.folder = folder
  }
}

/// What a conversation asks its Viewer to show.
public enum ViewerTarget: Equatable {
  /// A page, by an address or a file path.
  case page(String)
  /// A file, scrolled to a place when one is given.
  case file(URL, place: FilePlace? = nil)
}

/// Which items a Viewer keeps from its conversations, and how their ids are made.
public enum ViewerItems {
  /// What makes two addresses one page: the host and port of a site, the path of a file page, or the whole address of an applet's
  /// tab or a mod's pane. A blank page has none.
  public static func pageId(_ url: URL) -> String? {
    if url.isFileURL { return "page:" + url.standardizedFileURL.path }

    if [.applet, .mod].contains(ViewerItem.Kind(pageAddress: url.absoluteString)) { return "page:" + url.absoluteString }

    guard let host = url.host()?.lowercased(), !host.isEmpty else { return nil }

    return "page:" + (url.port.map { "\(host):\($0)" } ?? host)
  }

  /// The id of the file at `url`: `file:` and its standardized path.
  public static func fileId(_ url: URL) -> String { "file:" + url.standardizedFileURL.path }

  /// The id of the item at `address`: a file's for a path, a page's for anything else, nil for a page with no site. Paths are taken as
  /// written, without asking the file system, so a pinned tab's id stays the same when its file goes.
  public static func id(ofAddress address: String) -> String? {
    if address.hasPrefix("/") { return "file:" + address }

    guard let url = URL(string: address) else { return nil }

    return url.isFileURL ? "page:" + url.path : pageId(url)
  }

  /// The items a Viewer keeps: the pages and files the user opened, then what each conversation's transcript showed, in `shown`'s
  /// order. A page or file shown again keeps its place and the conversation and turn that first showed it, takes the transcript's
  /// origin over the user's and a call's over a link's, and a page takes the later address, title and picture.
  public static func kept(opened: [ViewerEntry], shown: [[ViewerItem]]) -> [ViewerItem] {
    var merged = Merged()

    for entry in opened { merged.add(ViewerItem(id: entry.id, origin: .opened, address: entry.address, title: entry.title)) }

    for item in shown.joined() { merged.add(item) }

    return merged.items
  }

  /// What one conversation's transcript showed, merged as ``kept(opened:shown:)`` merges: the pages its `preview_start` calls loaded
  /// and the files `show_file` and SendUserFile showed, in the order they first appeared, then the files and folders its replies link
  /// to that `exists` finds. Relative paths resolve in the transcript's folder.
  public static func shown(in source: ViewerTranscript, exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> [ViewerItem] {
    let transcript = source.transcript
    let folder = source.folder
    var merged = Merged()
    var turns: [String: Int] = [:]

    for turn in transcript.turns {
      for id in turn.toolCallIds { turns[id] = turn.id }
    }

    func add(_ item: ViewerItem) {
      var item = item
      item.session = source.session
      merged.add(item)
    }

    /// A subagent's call belongs to the turn of the Agent call that started it.
    func turn(of call: ToolCall) -> Int? {
      var call = call

      while turns[call.id] == nil, let parent = call.parentToolUseId.flatMap(transcript.toolCall) { call = parent }

      return turns[call.id]
    }

    for call in transcript.toolCalls where call.status == .completed && [.page, .shownFile, .sentFile].contains(call.kind) {
      let turn = turn(of: call)

      switch call.kind {
      case .page:
        if let page = PageCard(id: call.id, call: call), let id = URL(string: page.address).flatMap(pageId) {
          add(ViewerItem(id: id, origin: .preview, address: page.address, turn: turn, picture: page.thumbnail))
        }
      case .shownFile:
        if let path = call.input["path"]?.string { add(file(path, in: folder, origin: .showFile, turn: turn)) }
      default:
        for path in (call.input["files"]?.array ?? []).compactMap(\.string) { add(file(path, in: folder, origin: .sendFile, turn: turn)) }
      }
    }

    for turn in transcript.turns {
      for item in turn.items {
        guard case .text(let text) = item.content else { continue }

        for url in linkedFiles(in: text, folder: folder) where exists(url) {
          add(ViewerItem(id: fileId(url), origin: .linked, address: url.path, turn: turn.id))
        }
      }
    }

    return merged.items
  }

  /// Items in the order they first appeared, each id once.
  private struct Merged {
    var items: [ViewerItem] = []
    private var places: [String: Int] = [:]

    mutating func add(_ item: ViewerItem) {
      guard let place = places[item.id] else {
        places[item.id] = items.count
        items.append(item)
        return
      }

      if items[place].turn == nil {
        items[place].session = item.session
        items[place].turn = item.turn
      }

      items[place].address = item.address
      items[place].picture = item.picture ?? items[place].picture

      if !item.title.isEmpty { items[place].title = item.title }

      if items[place].origin == .opened || item.isFromClaude && !items[place].isFromClaude { items[place].origin = item.origin }
    }
  }

  /// The files and folders a reply points at, in order: markdown links to paths, and code spans that are absolute or `~` paths.
  public static func linkedFiles(in text: String, folder: URL) -> [URL] {
    text.matches(of: /\]\(<?([^)\s>]+)>?\)|`(~?\/[^`\s]+)`/).compactMap { match in
      (match.1 ?? match.2).flatMap { FilePaths.target(ofLink: String($0), in: folder) }
    }
  }

  /// A file was renamed: what the user opened under its old id takes `entry`, the new path's, in its place among `opened` and `kept`.
  /// When the transcript showed the file too, or the new path is kept already, the old entry goes and nothing takes its place.
  public static func rename(_ old: String, to entry: ViewerEntry, opened: inout [ViewerEntry], kept: inout [ViewerItem]) {
    let place = kept.firstIndex { $0.id == old && $0.origin == .opened }

    if let place, let opening = opened.firstIndex(where: { $0.id == old }), !kept.contains(where: { $0.id == entry.id }) {
      opened[opening] = entry
      kept[place] = ViewerItem(id: entry.id, origin: .opened, address: entry.address, title: entry.title)
      return
    }

    opened.removeAll { $0.id == old }

    if let place { kept.remove(at: place) }
  }


  private static func file(_ path: String, in folder: URL, origin: ViewerItem.Origin, turn: Int?) -> ViewerItem {
    let url = FilePaths.resolve(path, in: folder)

    return ViewerItem(id: fileId(url), origin: origin, address: url.path, turn: turn)
  }
}

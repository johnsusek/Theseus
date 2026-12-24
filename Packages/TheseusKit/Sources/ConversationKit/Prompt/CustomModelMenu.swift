import AppKit
import ClaudeWorkspace
import TheseusCore

/// The model menu's section for the servers in Settings › Models: one server's models listed in place, several servers' in a submenu
/// each. Opening the menu lists every server's models again, and the section follows the catalog, so a menu that is open takes the
/// new lists as they arrive.
@MainActor
package enum CustomModelMenu {
  /// Marks the section's items, so a change to the catalog can find and replace them in their menu.
  private static let tag = 0x6d6f64

  /// Empty when Settings has no servers. Otherwise the section is rebuilt in its menu whenever the catalog changes, for as long as
  /// its header item lives.
  static func items(for conversation: ConversationController) -> [NSMenuItem] {
    let catalog = conversation.host.modelServers
    catalog.rereadIfUnreadable()
    let header = NSMenuItem.sectionHeader(title: String(localized: .conversationSettingsCustomModels))
    let items = section(header, catalog, conversation)
    guard !catalog.servers.isEmpty else { return items }

    let watch = SectionWatch(header: header, conversation: conversation)
    header.representedObject = watch
    keepCurrent(watch) { watch in
      guard let header = watch.header, let conversation = watch.conversation else { return }

      let rebuilt = section(header, catalog, conversation)
      guard let menu = header.menu, let index = menu.items.firstIndex(where: { $0.tag == tag }) else { return }

      for item in menu.items where item.tag == tag { menu.removeItem(item) }

      for (offset, item) in rebuilt.enumerated() { menu.insertItem(item, at: index + offset) }
    }

    return items
  }

  /// What a failed model list fetch shows, here and in Settings › Models.
  package static func failureText(_ error: any Error, server: ModelServer) -> String {
    guard let failure = error as? ModelListFetch.Failure else {
      return String(localized: .modelsFetchFailed(url: server.baseURL.appending(path: "v1/models").absoluteString, reason: error.localizedDescription))
    }

    return String(localized: .modelsFetchFailed(url: failure.url.absoluteString, reason: String(localized: .modelsStatus(status: failure.status))))
  }

  private static func section(_ header: NSMenuItem, _ catalog: ModelServerCatalog, _ conversation: ConversationController) -> [NSMenuItem] {
    let servers = catalog.servers
    let rows: [NSMenuItem]

    if catalog.serversError != nil {
      rows = [note(String(localized: .modelsLoadFailed))]
    } else if servers.count > 1 {
      rows = servers.map { server in
        let item = NSMenuItem(title: server.name, action: nil, keyEquivalent: "")
        item.submenu = NSMenu()
        item.submenu?.items = models(of: server, catalog, conversation)
        return item
      }
    } else if let server = servers.first {
      rows = models(of: server, catalog, conversation)
    } else {
      return []
    }

    let all = [.separator(), header] + rows

    for item in all { item.tag = tag }

    return all
  }

  /// The fetched list, so the menu opens without waiting on the network. With none, the fetch's failure, or a note that it runs. A
  /// cached list that did not read shows why instead.
  private static func models(of server: ModelServer, _ catalog: ModelServerCatalog, _ conversation: ConversationController) -> [NSMenuItem] {
    if let error = catalog.cacheErrors[server.id] { return [note(error.localizedDescription)] }

    let failure = catalog.failures[server.id].map { failureText($0, server: server) }
    guard let listed = catalog.models[server.id] else { return [note(failure ?? String(localized: .conversationSettingsCustomModelsLoading))] }
    guard !listed.isEmpty else { return [note(failure ?? String(localized: .conversationSettingsNoCustomModels))] }

    return listed.map { model in
      let item = NSMenuItem(title: model.id, action: #selector(ConversationController.pickCustomModel(_:)), keyEquivalent: "")
      item.target = conversation
      item.representedObject = CustomModelRef(serverId: server.id, modelId: model.id)
      return item
    }
  }

  private static func note(_ text: String) -> NSMenuItem { NSMenuItem(title: text, action: nil, keyEquivalent: "") }
}

/// The section's watch of the catalog, which its header item holds, so the watch ends with the section.
@MainActor
private final class SectionWatch {
  weak var header: NSMenuItem?
  weak var conversation: ConversationController?

  init(header: NSMenuItem, conversation: ConversationController) {
    self.header = header
    self.conversation = conversation
  }
}

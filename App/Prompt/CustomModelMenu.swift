import AppKit
import ClaudeWorkspace
import TheseusCore

/// The model menu's section for the servers in Settings › Models: one server's models listed in place, several servers' in a submenu
/// each. Opening the menu lists every server's models again, and the open menu takes the new lists as they arrive.
@MainActor
enum CustomModelMenu {
  /// Marks the section's items, so a finished fetch can find and replace them in the open menu.
  private static let tag = 0x6d6f64
  private static var fetches: [UUID: Task<Void, Never>] = [:]
  /// Each server's last failed fetch, cleared by the next one that succeeds.
  private static var failures: [UUID: String] = [:]
  /// The section header of the menu built last, whose menu a finished fetch updates while it is open.
  private static weak var header: NSMenuItem?
  private static weak var openMenu: NSMenu?
  private static weak var conversation: ConversationController?

  /// Empty when Settings has no servers.
  static func items(for conversation: ConversationController) -> [NSMenuItem] {
    let store = conversation.services.workspace.modelServers
    let servers: [ModelServer]

    do {
      servers = try store.servers()
    } catch {
      return section([note(String(localized: .modelsLoadFailed))])
    }

    return build(servers, store: store, conversation: conversation)
  }

  /// A model menu holding the section opened, so every server's models are listed again for it.
  static func opened(_ menu: NSMenu, for conversation: ConversationController) {
    let store = conversation.services.workspace.modelServers
    openMenu = menu
    self.conversation = conversation

    do {
      for server in try store.servers() where fetches[server.id] == nil { fetch(server, store: store) }
    } catch {
      log.error("Model servers not read: \(error.localizedDescription, privacy: .public)")
    }
  }

  static func closed(_ menu: NSMenu) {
    if openMenu === menu { openMenu = nil }
  }

  /// What a failed model list fetch shows, here and in Settings › Models.
  static func failureText(_ error: any Error, server: ModelServer) -> String {
    guard let failure = error as? ModelListFetch.Failure else {
      return String(localized: .modelsFetchFailed(url: server.baseURL.appending(path: "v1/models").absoluteString, reason: error.localizedDescription))
    }

    return String(localized: .modelsFetchFailed(url: failure.url.absoluteString, reason: String(localized: .modelsStatus(status: failure.status))))
  }

  private static func build(_ servers: [ModelServer], store: ModelServerStore, conversation: ConversationController) -> [NSMenuItem] {
    guard servers.count > 1 else { return servers.first.map { section(models(of: $0, store: store, conversation: conversation)) } ?? [] }

    return section(servers.map { server in
      let item = NSMenuItem(title: server.name, action: nil, keyEquivalent: "")
      item.submenu = NSMenu()
      item.submenu?.items = models(of: server, store: store, conversation: conversation)
      return item
    })
  }

  private static func section(_ items: [NSMenuItem]) -> [NSMenuItem] {
    let title = NSMenuItem.sectionHeader(title: String(localized: .conversationSettingsCustomModels))
    header = title
    let all = [.separator(), title] + items

    for item in all { item.tag = tag }

    return all
  }

  /// The cached list, so the menu opens without waiting on the network. With none, the fetch's failure, or a note that it runs.
  private static func models(of server: ModelServer, store: ModelServerStore, conversation: ConversationController) -> [NSMenuItem] {
    let cached: [ServerModel]?

    do {
      cached = try store.cachedModels(of: server.id)
    } catch {
      return [note(error.localizedDescription)]
    }

    guard let cached else { return [note(failures[server.id] ?? String(localized: .conversationSettingsCustomModelsLoading))] }
    guard !cached.isEmpty else { return [note(failures[server.id] ?? String(localized: .conversationSettingsNoCustomModels))] }

    return cached.map { model in
      let item = NSMenuItem(title: model.id, action: #selector(ConversationController.pickCustomModel(_:)), keyEquivalent: "")
      item.target = conversation
      item.representedObject = CustomModelRef(serverId: server.id, modelId: model.id)
      return item
    }
  }

  private static func note(_ text: String) -> NSMenuItem { NSMenuItem(title: text, action: nil, keyEquivalent: "") }

  private static func fetch(_ server: ModelServer, store: ModelServerStore) {
    fetches[server.id] = Task {
      do {
        let listed = try await ModelListFetch.models(of: server, apiKey: ModelServerStore.apiKey(for: server.id))
        let current = try store.server(server.id)

        // A server deleted or pointed elsewhere during the fetch keeps the list Settings cached for it, or none.
        if current?.baseURL == server.baseURL, current?.auth == server.auth { try store.cache(listed, of: server.id) }

        failures[server.id] = nil
      } catch {
        failures[server.id] = failureText(error, server: server)
      }

      fetches[server.id] = nil
      refreshOpenMenu(store: store)
    }
  }

  /// Swaps the section in the menu that is open, if it is still open.
  private static func refreshOpenMenu(store: ModelServerStore) {
    guard let menu = header?.menu, menu === openMenu, let conversation, let index = menu.items.firstIndex(where: { $0.tag == tag }) else { return }

    let servers: [ModelServer]

    do {
      servers = try store.servers()
    } catch {
      return log.error("Model servers not read: \(error.localizedDescription, privacy: .public)")
    }

    for item in menu.items where item.tag == tag { menu.removeItem(item) }

    for (offset, item) in build(servers, store: store, conversation: conversation).enumerated() { menu.insertItem(item, at: index + offset) }
  }
}

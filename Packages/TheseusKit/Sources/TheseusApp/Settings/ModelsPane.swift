import ConversationKit
import SwiftUI
import TheseusCore

/// The servers whose models a new conversation can run on: a list with +/- on the left, the selected server's fields and its models on
/// the right. Edits save as they are made; the API key goes to the Keychain.
struct ModelsPane: View {
  let services: AppServices
  private var catalog: ModelServerCatalog { services.modelServers }
  @State private var selection: ModelServer.ID?
  @State private var apiKey = ""
  /// The selected server's key as the Keychain has it, so only the user's edits are saved.
  @State private var savedKey = ""
  @State private var failure: ModelsFailure?

  var body: some View {
    let selected = selection.flatMap(catalog.server)

    HStack(alignment: .top, spacing: 16) {
      VStack(spacing: 0) {
        List(catalog.servers, selection: $selection) { server in
          Text(server.name)
        }
        .listStyle(.bordered)
        .onDeleteCommand { remove() }

        HStack(spacing: 0) {
          Button(String(localized: .modelsAddServer), systemImage: "plus") { add() }
            .help(String(localized: .modelsAddServer))
          Button(String(localized: .modelsRemoveServer), systemImage: "minus") { remove() }
            .help(String(localized: .modelsRemoveServer))
            .disabled(selection == nil)
          Spacer()
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.top, 6)
      }
      .frame(width: 160)

      if let selected {
        detail(selected)
      } else {
        ContentUnavailableView(String(localized: .modelsNoServers), systemImage: "server.rack")
      }
    }
    .padding(20)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .onAppear(perform: load)
    .onChange(of: selection) { select() }
    .onChange(of: apiKey) { saveKey() }
    .task(id: FetchKey(server: selected, apiKey: apiKey)) { await fetch() }
    .alert(failure?.title ?? "", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
    } message: {
      Text(failure?.message ?? "")
    }
  }

  private func detail(_ selected: ModelServer) -> some View {
    let server = Binding(get: { catalog.server(selected.id) ?? selected }, set: { save($0) })
    let listed = catalog.models[selected.id] ?? []

    return VStack(alignment: .leading, spacing: 12) {
      Form {
        TextField(String(localized: .modelsName), text: server.name)
        TextField(String(localized: .modelsAddress), value: server.baseURL, format: .url)

        Picker(String(localized: .modelsAuth), selection: server.auth) {
          Text(.modelsAuthKeyHeader).tag(ModelServer.Auth.apiKey)
          Text(.modelsAuthBearer).tag(ModelServer.Auth.bearer)
        }

        SecureField(String(localized: .modelsKey), text: $apiKey)
        TextField(String(localized: .modelsContext), value: server.contextTokens, format: .number)
          .disabled(!listed.isEmpty && listed.allSatisfy { $0.contextTokens != nil })
        TextField(String(localized: .modelsOutput), value: server.outputTokens, format: .number)
        Toggle(String(localized: .modelsLean), isOn: server.lean)
          .help(String(localized: .modelsLeanHelp))
        Toggle(String(localized: .modelsImages), isOn: server.images)
          .disabled(!listed.isEmpty && listed.allSatisfy { $0.images != nil })
      }
      .formStyle(.columns)

      if let fetchFailure = catalog.failures[selected.id] {
        Text(CustomModelMenu.failureText(fetchFailure, server: selected))
          .foregroundStyle(.secondary)
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      } else {
        Table(listed) {
          TableColumn(String(localized: .modelsColumnModel)) { model in
            Text(model.id)
              .textSelection(.enabled)
          }

          TableColumn(String(localized: .modelsColumnContext)) { model in
            Text(model.contextTokens.map { $0.formatted() } ?? "")
          }
          .width(80)

          TableColumn(String(localized: .modelsColumnImages)) { model in
            if model.images == true { Image(systemName: "checkmark") }
          }
          .width(50)
        }
      }
    }
  }

  private func load() {
    catalog.rereadIfUnreadable()

    if let error = catalog.serversError { failure = ModelsFailure(.Shared.modelsLoadFailed, error) }

    selection = selection ?? catalog.servers.first?.id
    select()
  }

  /// Reads the selected server's key, and tells of a cached list of its models that did not read.
  private func select() {
    // The previous server's key must not stay in the field, where a fetch would send it to this server.
    apiKey = ""
    savedKey = ""
    guard let selection else { return }

    if let error = catalog.cacheErrors[selection] { failure = ModelsFailure(.Shared.modelsLoadFailed, error) }

    do {
      apiKey = try catalog.apiKey(for: selection) ?? ""
      savedKey = apiKey
    } catch {
      failure = ModelsFailure(.Shared.modelsLoadFailed, error)
    }
  }

  private func add() {
    let server = ModelServer(name: String(localized: .modelsNewServer), baseURL: URL(string: "http://localhost:1234")!)
    save(server)
    selection = server.id
  }

  private func remove() {
    guard let selection, let index = catalog.servers.firstIndex(where: { $0.id == selection }) else { return }

    do {
      try catalog.remove(selection)
    } catch {
      failure = ModelsFailure(.modelsSaveFailed, error)
    }

    let servers = catalog.servers
    self.selection = servers.indices.contains(index) ? servers[index].id : servers.last?.id
  }

  private func save(_ server: ModelServer) {
    do {
      try catalog.save(server)
    } catch {
      failure = ModelsFailure(.modelsSaveFailed, error)
    }
  }

  private func saveKey() {
    guard let selection, apiKey != savedKey else { return }

    do {
      try catalog.setAPIKey(apiKey, for: selection)
      savedKey = apiKey
    } catch {
      failure = ModelsFailure(.modelsSaveFailed, error)
    }
  }

  /// Lists the selected server's models once its URL, auth or key has stopped changing for half a second.
  private func fetch() async {
    guard let selection else { return }

    do {
      try await Task.sleep(for: .milliseconds(500))
    } catch {
      return
    }

    catalog.fetch(selection)
  }
}

/// A load or save that failed, which the pane shows in an alert on its window.
private struct ModelsFailure {
  let title: String
  let message: String

  init(_ title: LocalizedStringResource, _ error: any Error) {
    self.title = String(localized: title)
    message = error.localizedDescription
  }
}

/// What a model list depends on, so the fetch reruns when any of it changes and not when the name or context does.
private struct FetchKey: Hashable {
  var serverId: UUID?
  var baseURL: URL?
  var auth: ModelServer.Auth?
  var apiKey: String

  init(server: ModelServer?, apiKey: String) {
    serverId = server?.id
    baseURL = server?.baseURL
    auth = server?.auth
    self.apiKey = apiKey
  }
}

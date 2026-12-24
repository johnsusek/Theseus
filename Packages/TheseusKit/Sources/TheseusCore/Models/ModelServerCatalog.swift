import ClaudeWorkspace
import Foundation
import Security
import TheseusStorage

/// The model servers of Settings › Models, each server's last fetched models and its fetches. The servers are saved as one JSON
/// list and each server's models are cached, so a menu opens without waiting on the network. Made once by the app, which Settings ›
/// Models, the model menu, shortcodes and the launcher all read.
/// Another process's edits to a list that reads are not seen until the app launches again.
@MainActor @Observable
public final class ModelServerCatalog {
  /// In Settings order. Empty before the first save, and while `serversError` is set.
  public private(set) var servers: [ModelServer] = []
  /// Why the saved list could not be read. While it is set, launches on a custom model fail with it, saves are refused so the file
  /// is never written over, and each use reads the file again.
  public private(set) var serversError: (any Error)?
  /// Each server's last fetched models; no entry for a server whose models were never fetched.
  public private(set) var models: [UUID: [ServerModel]] = [:]
  /// Why a server's cached models could not be read. Launches on any server, and sends with images on that one, fail with it until a
  /// fetch rewrites the cache.
  public private(set) var cacheErrors: [UUID: any Error] = [:]
  /// Each server's last failed fetch, until one succeeds.
  public private(set) var failures: [UUID: any Error] = [:]
  @ObservationIgnored private var fetches: [UUID: Task<Void, Never>] = [:]
  @ObservationIgnored private var list: StoredValue<[ModelServer]>
  @ObservationIgnored private let cacheDirectory: URL
  @ObservationIgnored private let load: ModelListFetch.Load

  /// Reads the saved servers and their cached models. `load` answers the fetches' requests.
  public init(listURL: URL = AppPaths.support.appending(path: "model-servers.json"), cacheDirectory: URL = AppPaths.caches.appending(path: "Model Lists", directoryHint: .isDirectory), load: @escaping ModelListFetch.Load = { try await URLSession.shared.data(for: $0) }) {
    list = StoredValue(StoreFile(listURL), default: [])
    self.cacheDirectory = cacheDirectory
    self.load = load
    servers = list.value
    serversError = list.readError
    readCaches()
  }

  /// Reads the saved list again while it is unreadable, so a failure that has passed clears itself. Starts and resumes on a custom
  /// model, the model menu and Settings › Models call it before they read the servers.
  public func rereadIfUnreadable() {
    guard serversError != nil else { return }

    list.reload()
    guard list.readError == nil else { return }

    servers = list.value
    serversError = nil
    readCaches()
  }

  /// Nil when Settings has no server with that id.
  public func server(_ id: UUID) -> ModelServer? { servers.first { $0.id == id } }

  /// Every server's fetched models, in Settings order, which the model menu lists and shortcodes match.
  public var listedModels: [CustomModelRef] { servers.flatMap { server in (models[server.id] ?? []).map { CustomModelRef(serverId: server.id, modelId: $0.id) } } }

  /// Whether `ref`'s model takes images: its fetched entry's type, else its server's setting.
  public func takesImages(_ ref: CustomModelRef) throws -> Bool {
    rereadIfUnreadable()
    guard let server = server(ref.serverId) else { throw serversError ?? CustomModelLaunch.Failure.serverMissing(ref) }

    if let error = cacheErrors[server.id] { throw error }

    return models[server.id]?.first { $0.id == ref.modelId }?.images ?? server.images
  }

  /// Saves `server` in place of the entry with its id, or after the others when it is new. Refused while the list is unreadable.
  public func save(_ server: ModelServer) throws {
    var saved = servers

    if let index = saved.firstIndex(where: { $0.id == server.id }) {
      saved[index] = server
    } else {
      saved.append(server)
    }

    try list.save(saved)
    servers = saved
  }

  /// Saves the list without the server, and drops its fetch, its models and its API key. Refused while the list is unreadable.
  public func remove(_ id: UUID) throws {
    let kept = servers.filter { $0.id != id }
    try list.save(kept)
    servers = kept
    fetches.removeValue(forKey: id)?.cancel()
    models[id] = nil
    cacheErrors[id] = nil
    failures[id] = nil
    try setAPIKey(nil, for: id)

    do {
      try FileManager.default.removeItem(at: cache(of: id).url)
    } catch CocoaError.fileNoSuchFile {
      return
    }
  }

  /// Lists the server's models again, replacing a fetch of it that runs. The list is cached unless the server was deleted or pointed
  /// elsewhere meanwhile, which keeps the models it had.
  public func fetch(_ id: UUID) {
    guard let server = server(id) else { return }

    fetches[id]?.cancel()
    fetches[id] = Task {
      do {
        let listed = try await ModelListFetch.models(of: server, apiKey: apiKey(for: id), load: load)
        guard !Task.isCancelled else { return }

        let current = self.server(id)

        if current?.baseURL == server.baseURL, current?.auth == server.auth {
          try cache(of: id).write(listed)
          models[id] = listed
          cacheErrors[id] = nil
        }

        failures[id] = nil
      } catch {
        // URLSession reports a cancelled task as URLError.cancelled, not CancellationError.
        guard !Task.isCancelled else { return }

        failures[id] = error
      }

      fetches[id] = nil
    }
  }

  /// Lists the models of every server that has no fetch running, reading the saved list first if it was unreadable.
  public func fetchAll() {
    rereadIfUnreadable()

    for server in servers where fetches[server.id] == nil { fetch(server.id) }
  }

  private func readCaches() {
    for server in servers {
      do {
        models[server.id] = try cache(of: server.id).read()
      } catch {
        cacheErrors[server.id] = error
      }
    }
  }

  private func cache(of serverId: UUID) -> StoreFile<[ServerModel]> { StoreFile(cacheDirectory.appending(path: "\(serverId.uuidString).json")) }

  // MARK: Keychain

  private static let keychainService = "net.johnsolo.Theseus.model-server"

  /// The server's API key; nil when none is set.
  public func apiKey(for serverId: UUID) throws -> String? {
    let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.keychainService, kSecAttrAccount as String: serverId.uuidString, kSecReturnData as String: true]
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess else { throw KeychainError(status: status) }

    return (result as? Data).map { String(decoding: $0, as: UTF8.self) }
  }

  /// Saves the server's API key, or deletes it when nil or empty.
  public func setAPIKey(_ key: String?, for serverId: UUID) throws {
    let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.keychainService, kSecAttrAccount as String: serverId.uuidString]
    let deleted = SecItemDelete(item as CFDictionary)
    guard deleted == errSecSuccess || deleted == errSecItemNotFound else { throw KeychainError(status: deleted) }
    guard let key, !key.isEmpty else { return }

    var added = item
    added[kSecValueData as String] = Data(key.utf8)
    let status = SecItemAdd(added as CFDictionary, nil)
    guard status == errSecSuccess else { throw KeychainError(status: status) }
  }
}

/// A Keychain call that failed, with the message Security gives for its status.
public struct KeychainError: LocalizedError, Sendable {
  /// The status the Keychain call returned.
  public let status: OSStatus
  public var errorDescription: String? { SecCopyErrorMessageString(status, nil) as String? }
}

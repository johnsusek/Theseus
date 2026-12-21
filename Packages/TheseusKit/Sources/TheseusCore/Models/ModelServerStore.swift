import ClaudeWorkspace
import Foundation
import Security
import TheseusStorage

/// The model servers, saved as one JSON list, and each server's last fetched model list, cached so the picker opens without waiting
/// on the network.
public struct ModelServerStore: Sendable {
  public let listURL: URL
  public let cacheDirectory: URL

  public init(listURL: URL = AppPaths.support.appending(path: "model-servers.json"), cacheDirectory: URL = AppPaths.caches.appending(path: "Model Lists", directoryHint: .isDirectory)) {
    self.listURL = listURL
    self.cacheDirectory = cacheDirectory
  }

  /// Empty before the first save.
  public func servers() throws -> [ModelServer] { try StoreFile(listURL).read() ?? [] }

  public func save(_ servers: [ModelServer]) throws { try StoreFile(listURL).write(servers) }

  /// Nil when the server's models were never fetched.
  public func cachedModels(of serverId: UUID) throws -> [ServerModel]? { try StoreFile(cacheURL(serverId)).read() }

  /// Replaces the server's cached list whatever it held, readable or not, since a fetch can always make it again.
  public func cache(_ models: [ServerModel], of serverId: UUID) throws { try StoreFile(cacheURL(serverId)).write(models) }

  /// Nil when Settings has no server with that id.
  public func server(_ id: UUID) throws -> ModelServer? { try servers().first { $0.id == id } }

  /// Whether `ref`'s model takes images: its cached entry's type, else its server's setting.
  public func takesImages(_ ref: CustomModelRef) throws -> Bool {
    guard let server = try server(ref.serverId) else { throw CustomModelLaunch.Failure.serverMissing(ref) }

    return try cachedModels(of: server.id)?.first { $0.id == ref.modelId }?.images ?? server.images
  }

  /// Saves the list without the server and drops its cached models and its API key.
  public func remove(_ serverId: UUID) throws {
    try save(servers().filter { $0.id != serverId })
    try Self.setAPIKey(nil, for: serverId)

    do {
      try FileManager.default.removeItem(at: cacheURL(serverId))
    } catch CocoaError.fileNoSuchFile {
      return
    }
  }

  private func cacheURL(_ serverId: UUID) -> URL { cacheDirectory.appending(path: "\(serverId.uuidString).json") }

  // MARK: Keychain

  private static let keychainService = "net.johnsolo.Theseus.model-server"

  /// The server's API key; nil when none is set.
  public static func apiKey(for serverId: UUID) throws -> String? {
    let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keychainService, kSecAttrAccount as String: serverId.uuidString, kSecReturnData as String: true]
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess else { throw KeychainError(status: status) }

    return (result as? Data).map { String(decoding: $0, as: UTF8.self) }
  }

  /// Saves the server's API key, or deletes it when nil or empty.
  public static func setAPIKey(_ key: String?, for serverId: UUID) throws {
    let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keychainService, kSecAttrAccount as String: serverId.uuidString]
    let deleted = SecItemDelete(item as CFDictionary)
    guard deleted == errSecSuccess || deleted == errSecItemNotFound else { throw KeychainError(status: deleted) }
    guard let key, !key.isEmpty else { return }

    var added = item
    added[kSecValueData as String] = Data(key.utf8)
    let status = SecItemAdd(added as CFDictionary, nil)
    guard status == errSecSuccess else { throw KeychainError(status: status) }
  }
}

public struct KeychainError: LocalizedError, Sendable {
  public let status: OSStatus
  public var errorDescription: String? { SecCopyErrorMessageString(status, nil) as String? }
}

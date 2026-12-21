import ClaudeEngine
import Foundation

extension InitializeInfo.Model {
  /// The models the last process reported, so a conversation with none running still offers them.
  @MainActor public static var lastReported: [InitializeInfo.Model] = {
    guard let data = UserDefaults.standard.data(forKey: "LastModels") else { return [] }

    do {
      return try JSONDecoder().decode([InitializeInfo.Model].self, from: data)
    } catch {
      log.error("Last models not read: \(error.localizedDescription, privacy: .public)")
      return []
    }
  }() {
    didSet {
      do {
        UserDefaults.standard.set(try JSONEncoder().encode(lastReported), forKey: "LastModels")
      } catch {
        log.error("Last models not saved: \(error.localizedDescription, privacy: .public)")
      }
    }
  }
}

import ClaudeEngine
import ClaudeWorkspace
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

extension SessionSettings {
  /// What a new conversation starts with: the model, effort, permission mode and fast mode last picked in any conversation.
  @MainActor public static var lastChosen: SessionSettings {
    get {
      guard let data = UserDefaults.standard.data(forKey: "LastSessionSettings") else { return SessionSettings() }

      do {
        return try JSONDecoder().decode(SessionSettings.self, from: data)
      } catch {
        log.error("Last session settings not read: \(error.localizedDescription, privacy: .public)")
        return SessionSettings()
      }
    }
    set {
      do {
        UserDefaults.standard.set(try JSONEncoder().encode(newValue), forKey: "LastSessionSettings")
      } catch {
        log.error("Last session settings not saved: \(error.localizedDescription, privacy: .public)")
      }
    }
  }
}

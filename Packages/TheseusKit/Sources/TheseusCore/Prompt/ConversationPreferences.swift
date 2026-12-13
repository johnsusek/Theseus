import ClaudeEngine
import ClaudeWorkspace
import Foundation

extension InitializeInfo.Model {
  /// The models the last process reported, so a conversation with none running still offers them.
  @MainActor public static var lastReported = UserDefaults.standard.data(forKey: "LastModels").flatMap { try? JSONDecoder().decode([Self].self, from: $0) } ?? [] {
    didSet { UserDefaults.standard.set(try? JSONEncoder().encode(lastReported), forKey: "LastModels") }
  }
}

extension SessionSettings {
  /// What a new conversation starts with: the model, effort, permission mode and fast mode last picked in any conversation.
  @MainActor public static var lastChosen: SessionSettings {
    get { UserDefaults.standard.data(forKey: "LastSessionSettings").flatMap { try? JSONDecoder().decode(SessionSettings.self, from: $0) } ?? SessionSettings() }
    set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "LastSessionSettings") }
  }
}

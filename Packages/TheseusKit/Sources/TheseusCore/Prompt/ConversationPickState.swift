import ClaudeEngine
import ClaudeWorkspace
import Foundation

/// Keeps a conversation's pending picks visible until the process has answered them all.
@MainActor
public final class ConversationPickState {
  public typealias Values = (settings: SessionSettings, model: InitializeInfo.Model?)

  private var held: SessionSettings?
  private var applying = 0

  public init() {}

  /// The settings in force, or those the next launch will pass.
  public func applied(to session: Session?, among models: [InitializeInfo.Model]) -> Values {
    if let live = session?.live, live.isRunning {
      return (SessionSettings(model: live.model, effort: live.effort, permissionMode: live.permissionMode, fastMode: live.fastMode), live.modelInfo)
    }

    let settings = session?.settings ?? SessionSettings()
    return (settings, models.first { $0.value == settings.model })
  }

  public func displayedEffort(_ applied: String?) -> String? { held?.effort ?? applied }

  /// Pending picks override the applied settings. A shortcode still in the draft overrides the model and effort.
  public func displayed(_ applied: Values, among models: [InitializeInfo.Model], draft: String) -> Values {
    var settings = applied.settings
    settings.effort = displayedEffort(settings.effort)
    settings.permissionMode = held?.permissionMode ?? settings.permissionMode
    settings.fastMode = held?.fastMode ?? settings.fastMode

    let code = Shortcode.prefix(of: draft, among: models, keeping: settings.effort)?.shortcode

    if let code { settings.effort = code.effort }

    guard let modelID = code?.model ?? held?.model else { return (settings, applied.model) }

    settings.model = modelID
    return (settings, models.first { $0.value == modelID })
  }

  /// Applies a pick to the live process or saves it for launch. Successful picks become defaults when requested.
  public func change(in session: Session, workspace: Workspace, remembers: Bool, _ edit: @escaping (inout SessionSettings) -> Void, apply: @escaping (LiveSession) async throws -> Void, changed: @escaping () -> Void, report: @escaping (any Error) -> Void) {
    begin(edit)
    changed()

    func complete(_ result: Result<Void, any Error>) {
      switch result {
      case .success:
        if remembers { edit(&SessionSettings.lastChosen) }
      case .failure(let error):
        report(error)
      }

      finish()
      changed()
    }

    guard let live = session.live, live.isRunning else {
      complete(Result { try workspace.changeSettings(of: session, edit) })
      return
    }

    Task {
      do {
        try await apply(live)
        complete(.success(()))
      } catch {
        complete(.failure(error))
      }
    }
  }

  func begin(_ edit: (inout SessionSettings) -> Void) {
    var settings = held ?? SessionSettings()
    edit(&settings)
    held = settings
    applying += 1
  }

  func finish() {
    applying -= 1
    if applying == 0 { held = nil }
  }
}

extension SessionSettings {
  /// What a new conversation starts with: the model, effort, permission mode and fast mode last picked in any conversation.
  @MainActor public static var lastChosen: SessionSettings {
    get { UserDefaults.standard.data(forKey: "LastSessionSettings").flatMap { try? JSONDecoder().decode(SessionSettings.self, from: $0) } ?? SessionSettings() }
    set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "LastSessionSettings") }
  }
}

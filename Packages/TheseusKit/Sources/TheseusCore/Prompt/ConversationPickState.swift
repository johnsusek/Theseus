import ClaudeEngine
import ClaudeWorkspace
import Foundation

/// Keeps a conversation's pending picks visible until the process has answered them all, and the picks a new conversation starts with.
@MainActor
public final class ConversationPickState {
  /// A conversation's settings and the model entry its model pick matches, nil when none does.
  public typealias Values = (settings: SessionSettings, model: InitializeInfo.Model?)

  private var held: SessionSettings?
  private var applying = 0
  private var settle: Task<Void, Never>?

  /// Makes a state with no pending picks.
  public init() {}

  /// What a new conversation starts with: the model, effort, permission mode and fast mode last picked in any conversation.
  public private(set) static var lastChosen: SessionSettings {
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

  /// Makes a pick part of what the next new conversation starts with.
  public static func remember(_ edit: (inout SessionSettings) -> Void) { edit(&lastChosen) }

  /// The settings in force, or those the next launch will pass.
  public func applied(to session: Session?, among models: [InitializeInfo.Model]) -> Values {
    if let live = session?.live, live.isRunning { return (live.applied, live.modelInfo) }

    let settings = session?.settings ?? SessionSettings()
    return (settings, models.model(value: settings.model))
  }

  /// The pending effort pick, else `applied`.
  public func displayedEffort(_ applied: String?) -> String? { held?.effort ?? applied }

  /// Pending picks override the applied settings. `code`, a shortcode still in the draft, overrides the model and effort.
  public func displayed(_ applied: Values, among models: [InitializeInfo.Model], code: Shortcode?) -> Values {
    var settings = applied.settings
    settings.effort = displayedEffort(settings.effort)
    settings.permissionMode = held?.permissionMode ?? settings.permissionMode
    settings.fastMode = held?.fastMode ?? settings.fastMode

    let code = code?.keeping(settings.effort, among: models)

    if let code { settings.effort = code.effort }

    guard let modelID = code?.model ?? held?.model else { return (settings, applied.model) }

    settings.model = modelID
    return (settings, models.model(value: modelID))
  }

  /// Applies a pick to the live process or saves it for launch. Successful picks become defaults when requested.
  public func change(in session: Session, workspace: Workspace, remembers: Bool, _ edit: @escaping (inout SessionSettings) -> Void, apply: @escaping (LiveSession) async throws -> Void, changed: @escaping () -> Void, report: @escaping (any Error) -> Void) {
    begin(edit)
    changed()

    func complete(_ result: Result<Void, any Error>) {
      switch result {
      case .success:
        if remembers { Self.remember(edit) }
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

  /// Shows the pick at once but applies it only once picks stop arriving, so a burst of presses sends just the last one.
  public func changeSoon(in session: Session, workspace: Workspace, remembers: Bool, _ edit: @escaping (inout SessionSettings) -> Void, apply: @escaping (LiveSession) async throws -> Void, changed: @escaping () -> Void, report: @escaping (any Error) -> Void) {
    if let settle {
      settle.cancel()
      var settings = held ?? SessionSettings()
      edit(&settings)
      held = settings
    } else {
      begin(edit)
    }

    changed()
    settle = Task {
      do {
        try await Task.sleep(for: .milliseconds(400))
      } catch {
        return
      }

      settle = nil
      change(in: session, workspace: workspace, remembers: remembers, edit, apply: apply, changed: changed, report: report)
      finish()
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

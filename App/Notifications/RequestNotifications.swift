import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore
import UserNotifications

/// Posts a notification for each permission request, question and `wrap_up` question a running session waits on, with buttons and a
/// reply field that answer it from the banner, and withdraws it once it is answered anywhere. Plan approvals get none. Also posts each
/// warning a running session's turn gets, such as the CLI's switch to another model.
@MainActor final class RequestNotifications {
  private static let permissionCategory = "request.permission"
  private static let replyAction = "reply"
  private static let allowAction = "allow"
  private static let denyAction = "deny"
  private static let choicePrefix = "choice."
  private static let reply = UNTextInputNotificationAction(identifier: replyAction, title: String(localized: .notificationActionReply), options: [], textInputButtonTitle: String(localized: .promptSend), textInputPlaceholder: String(localized: .conversationPlaceholderReply))

  private let workspace: Workspace
  /// The sessions whose process runs here, archived ones included, since they still ask.
  private let running: AttentionSummary
  /// Identifiers of the notifications posted and not yet withdrawn.
  private var posted: Set<String> = []
  /// Last turns seen running, so a `wrap_up` question posts only for a turn that ends while Theseus watches it.
  private var runningTurns: Set<String> = []
  private var categories: [String: UNNotificationCategory] = [:]
  /// Identifiers of the warnings seen, posted or not, and the sessions whose warnings are followed.
  private var seenWarnings: Set<String> = []
  private var watchedSessions: Set<String> = []

  init(workspace: Workspace) {
    self.workspace = workspace
    running = AttentionSummary { workspace.projects.flatMap(\.sessions).filter { $0.live?.isRunning == true } }
    let allow = UNNotificationAction(identifier: Self.allowAction, title: String(localized: .requestAllow))
    let deny = UNNotificationAction(identifier: Self.denyAction, title: String(localized: .requestDeny))
    categories[Self.permissionCategory] = UNNotificationCategory(identifier: Self.permissionCategory, actions: [allow, deny, Self.reply], intentIdentifiers: [])
  }

  /// Withdraws the request notifications a previous run left, whose buttons no longer reach a waiting request, then follows sessions.
  func start() {
    Task {
      let center = UNUserNotificationCenter.current()
      let identifiers = await center.deliveredNotifications().map(\.request.identifier)
      let stale = identifiers.filter { ($0.hasPrefix("request.") || $0.hasPrefix("ask.")) && !posted.contains($0) }
      center.removeDeliveredNotifications(withIdentifiers: stale)
    }
    keepCurrent(self) { notifications in notifications.update() }
  }

  private func update() {
    var current: Set<String> = []

    for session in running.sessions {
      // The summary catches up with a process that just exited a pass later, and its turn's end must not post a question.
      guard let live = session.live, live.isRunning else { continue }

      for request in live.pendingPermissions where RequestKind(request) != .plan {
        let id = "request.\(request.requestId)"
        current.insert(id)

        if !posted.contains(id) { post(request, in: session, id: id) }
      }

      guard let turn = session.transcript.turns.last else { continue }

      let found = warnings(in: turn, of: session.transcript).map { (id: "warning.\(session.id).\($0.id)", text: $0.text) }

      // The warnings a session had when Theseus started following it were shown before, or came while nobody watched.
      if watchedSessions.insert(session.id).inserted {
        seenWarnings.formUnion(found.map(\.id))
      } else {
        for warning in found where seenWarnings.insert(warning.id).inserted { post(warning: warning.text, in: session, id: warning.id) }
      }

      let key = "ask.\(session.id).\(turn.id)"

      if turn.status == .running {
        runningTurns.insert(key)
        continue
      }

      guard runningTurns.remove(key) != nil || posted.contains(key), let step = nextStep(of: turn, in: session.transcript), let ask = step.ask else { continue }

      current.insert(key)

      if !posted.contains(key) { post(title: ask, body: step.recap, choices: step.actions, in: session, id: key, request: nil, turn: "\(turn.id)") }
    }

    let stale = posted.subtracting(current)
    guard !stale.isEmpty else { return }

    posted.subtract(stale)
    UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: Array(stale))
  }

  private func post(_ request: PermissionRequest, in session: Session, id: String) {
    guard RequestKind(request) == .question else {
      let projectName = (session.project?.path ?? session.workingDirectory).lastPathComponent
      return post(title: requestSummary(request, projectName: projectName), body: "", choices: nil, in: session, id: id, request: request)
    }

    let questions = request.questions
    // A form of several questions takes only a reply, as the prompt field answers it.
    let choices = questions.count == 1 ? questions[0].options.map(\.label) : []
    post(title: questions.first?.question ?? "", body: "", choices: choices, in: session, id: id, request: request)
  }

  /// `choices` nil gives the permission buttons; otherwise one button per choice, then the reply field. `turn` names the turn a
  /// `wrap_up` question ended.
  private func post(title: String, body: String, choices: [String]?, in session: Session, id: String, request: PermissionRequest?, turn: String = "") {
    posted.insert(id)

    let content = UNMutableNotificationContent()
    content.title = title
    content.subtitle = session.title ?? ""
    content.body = body
    content.sound = .default
    content.categoryIdentifier = choices.map(category) ?? Self.permissionCategory
    content.userInfo = ["session": session.id, "request": request?.requestId ?? "", "turn": turn, "choices": choices ?? []]

    Task { [weak self, categories = Set(categories.values)] in
      let center = UNUserNotificationCenter.current()
      center.setNotificationCategories(categories)

      do {
        // Reading the categories back waits for the set to land, or the first notification of a new category shows no buttons.
        _ = await center.notificationCategories()
        // The request may have been answered meanwhile, and a banner withdrawn before it lands would stay.
        guard self?.posted.contains(id) == true else { return }

        try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))

        if self?.posted.contains(id) != true { center.removeDeliveredNotifications(withIdentifiers: [id]) }
      } catch {
        log.error("Request notification not posted: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  /// A warning stays in Notification Center after its turn moves on, unlike a request.
  private func post(warning: String, in session: Session, id: String) {
    let content = UNMutableNotificationContent()
    content.title = session.title ?? String(localized: .notificationWarning)
    content.body = warning
    content.sound = .default
    content.userInfo = ["session": session.id]

    Task {
      do {
        try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
      } catch {
        log.error("Warning notification not posted: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  /// The category for a set of button titles, registered on first use.
  private func category(_ choices: [String]) -> String {
    let id = "request.choices." + choices.joined(separator: "\u{1F}")
    guard categories[id] == nil else { return id }

    let buttons = choices.enumerated().map { index, title in UNNotificationAction(identifier: Self.choicePrefix + "\(index)", title: title) }
    categories[id] = UNNotificationCategory(identifier: id, actions: buttons + [Self.reply], intentIdentifiers: [])
    return id
  }

  /// Answers from a notification's button or reply field. A request answered meanwhile in the window, or a `wrap_up` question a
  /// later turn has moved past, is left as it is.
  func answer(action: String, session id: String, request requestId: String, turn: String, choices: [String], reply: String?) {
    guard let session = workspace.session(id) else { return }

    let text = action.hasPrefix(Self.choicePrefix) ? Int(action.dropFirst(Self.choicePrefix.count)).flatMap { choices.indices.contains($0) ? choices[$0] : nil } : reply
    let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

    guard !requestId.isEmpty else {
      guard !trimmed.isEmpty, posted.contains("ask.\(session.id).\(turn)") else { return }

      return send(trimmed, to: session, after: turn)
    }

    guard let live = session.live, let request = live.pendingPermissions.first(where: { $0.requestId == requestId }) else { return }

    if action == Self.allowAction || action == Self.denyAction { return session.answerPermission(request, allow: action == Self.allowAction) }

    guard !trimmed.isEmpty else { return }

    if RequestKind(request) == .permission { return live.respond(to: request, with: .deny(message: "The user denied this request and said: \(trimmed)")) }

    let questions = request.questions
    live.respond(to: request, with: questions.count == 1 ? .answer([questions[0].question: trimmed], to: request) : .deny(message: ownWordsPrefix + trimmed))
  }

  /// Sends a reply to a `wrap_up` question as the next prompt, as the card's buttons do, while that question's turn is still the last.
  private func send(_ text: String, to session: Session, after turn: String) {
    Task {
      do {
        let live = try await workspace.open(session, configure: GeneralSettings.configureLaunch)
        guard session.transcript.turns.last.map({ "\($0.id)" }) == turn, session.transcript.turns.last?.status != .running else { return }

        try await live.send(text)
      } catch let error as ProjectTrust.Required {
        let content = UNMutableNotificationContent()
        content.title = String(localized: .conversationSendFailed)
        content.subtitle = session.title ?? ""
        content.body = error.localizedDescription
        content.userInfo = ["session": session.id]

        do {
          try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        } catch {
          log.error("Reply failure notification not posted: \(error.localizedDescription, privacy: .public)")
        }
      } catch {
        log.error("Reply to \(session.id, privacy: .public) not sent: \(error.localizedDescription, privacy: .public)")
      }
    }
  }
}

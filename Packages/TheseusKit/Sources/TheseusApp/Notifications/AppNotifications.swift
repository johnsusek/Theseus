import AppKit
import ClaudeWorkspace
import TheseusCore
import UserNotifications

/// Notifications the model posts with the notify tool, the ones for dev servers that quit unwatched, new trigger files, and requests a
/// session waits on. Clicking one brings its conversation or its project's window forward, or asks to approve the trigger; a request's
/// buttons and reply field answer it without bringing Theseus forward. The app delegate makes it and sets it as the center's delegate.
@MainActor
public final class AppNotifications: NSObject, UNUserNotificationCenterDelegate {
  private let services: AppServices
  private lazy var requests = RequestNotifications(workspace: services.workspace)

  public init(services: AppServices) {
    self.services = services
  }

  /// Asks to show notifications, then follows the requests sessions wait on.
  public func start() {
    Task.detached { _ = await Self.authorize([.alert, .sound, .badge]) }
    requests.start()
  }

  /// Asks to show notifications, false when the user turned them off or the ask failed.
  nonisolated static func authorize(_ options: UNAuthorizationOptions) async -> Bool {
    do {
      return try await UNUserNotificationCenter.current().requestAuthorization(options: options)
    } catch {
      log.error("Notification authorization failed: \(error.localizedDescription, privacy: .public)")
      return false
    }
  }

  /// Posts `content` now under `id`, false when it could not, which the log names by `what`.
  @discardableResult
  static func post(_ content: UNNotificationContent, id: String = UUID().uuidString, what: String) async -> Bool {
    do {
      try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
      return true
    } catch {
      log.error("\(what, privacy: .public) not posted: \(error.localizedDescription, privacy: .public)")
      return false
    }
  }

  /// Posts a notification for a server that quit on its own, unless a window showing that project is in front.
  public func announce(_ server: PreviewServers.Run) {
    let isWatched = NSApp.isActive && services.windows.all.contains { $0.window?.isMainWindow == true && $0.servers.project == server.project }
    guard !isWatched else { return }

    let content = UNMutableNotificationContent()
    content.title = String(localized: .notificationServerQuit(server: server.name))
    content.subtitle = server.project.lastPathComponent
    content.body = server.menuStatus(now: .now) ?? ""
    content.sound = .default
    content.userInfo = ["project": server.project.path, "server": server.job.name, "isTask": server.job.isTask]

    Task {
      guard await Self.authorize([.alert, .sound]) else { return }

      await Self.post(content, what: "Server notification for \(server.name)")
    }
  }

  public nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
    let userInfo = response.notification.request.content.userInfo
    let id = userInfo["session"] as? String
    let project = userInfo["project"] as? String
    let trigger = userInfo["trigger"] as? String
    let server = userInfo["server"] as? String
    let isTask = userInfo["isTask"] as? Bool ?? false
    let action = response.actionIdentifier
    let reply = (response as? UNTextInputNotificationResponse)?.userText

    if action != UNNotificationDefaultActionIdentifier, action != UNNotificationDismissActionIdentifier, let id {
      let request = userInfo["request"] as? String ?? ""
      let turn = userInfo["turn"] as? String ?? ""
      let choices = userInfo["choices"] as? [String] ?? []
      return await MainActor.run { requests.answer(action: action, session: id, request: request, turn: turn, choices: choices, reply: reply) }
    }

    await MainActor.run {
      if let trigger, let project {
        NSApp.activate()
        return services.windows.showProject(at: URL(filePath: project, directoryHint: .isDirectory)).triggerApproval.approveTrigger(at: trigger)
      }

      // A server's window may have closed since, so the project opens again on the run that failed.
      if let project {
        NSApp.activate()
        let host = services.windows.showProject(at: URL(filePath: project, directoryHint: .isDirectory))

        if let server { host.servers.panel?.showLog(isTask ? .task(server) : .server(server)) }

        return
      }

      guard let id, let session = services.workspace.session(id) else { return }

      NSApp.activate()
      services.windows.showConversation(session)
    }
  }

  /// Called only while Theseus is frontmost, where notifications stay hidden; they still reach Notification Center.
  public nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.list] }
}

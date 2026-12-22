import AppKit
import ClaudeWorkspace
import TheseusCore
import UserNotifications

/// Closes every `claude` process and stops every dev server before the app exits, so none is orphaned. Quitting mid-turn asks first,
/// then saves those sessions for the next launch to resume, as the desktop app does. The app delegate makes it and forwards its
/// terminate callbacks.
@MainActor
public final class QuitCoordinator {
  /// Sessions that were mid-turn at quit.
  private static let resumeKey = "ResumeAtLaunch"
  /// Sessions that were waiting on a permission, question or plan approval at quit.
  private static let resumeWaitingKey = "ResumeWaitingAtLaunch"
  @usableFromInline static let resumeWorkingPrompt = "The app was quit while you were working. Please continue from where you left off."
  private static let resumeWaitingPrompt = "The app was quit while your last request to the user (a permission, question or plan approval) was waiting. It was never answered, so nothing was approved. Make the same request again and wait for the answer."

  private let services: AppServices

  public init(services: AppServices) {
    self.services = services
  }

  /// Asks before quitting mid-turn and about unsaved Viewer files, then replies later, once everything has stopped.
  public func shouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    // A turn waiting on a permission, question or plan approval is in progress too.
    let busy = runningLive().filter { $0.state != .idle }.compactMap(\.session)

    if let first = busy.first {
      let alert = NSAlert()
      alert.messageText = busy.count == 1 ? String(localized: .quitRunningOne) : String(localized: .quitRunningMany(count: busy.count))
      alert.informativeText = String(localized: busy.count == 1 ? .quitRunningDetailOne : .quitRunningDetailMany)
      alert.addButton(withTitle: String(localized: .quitConfirm))
      alert.addButton(withTitle: String(localized: .commonCancel))
      alert.addButton(withTitle: String(localized: .quitShowConversation))

      switch alert.runModal() {
      case .alertFirstButtonReturn: break
      case .alertThirdButtonReturn:
        services.windows.showConversation(first)
        return .terminateCancel
      default: return .terminateCancel
      }
    }

    Task {
      for conversation in services.windows.conversations {
        guard await conversation.viewer.drafts.confirmClosing(in: nil) else {
          sender.reply(toApplicationShouldTerminate: false)
          return
        }
      }

      // Read only now: a turn may have finished, or started, while the alerts were open.
      let running = runningLive()
      let working = running.filter { $0.state == .running && $0.pendingPermissions.isEmpty }.compactMap(\.session).map(\.id)
      let waiting = running.compactMap(\.session).filter { $0.activityState == .waiting }.map(\.id)
      let sheet = showSheet()
      async let servers: Void = services.previewServers.stopForQuit(grace: .seconds(1.5))

      await withTaskGroup(of: Void.self) { group in
        for engine in running.map(\.engine) {
          group.addTask { await engine.close(timeout: .seconds(2)) }
        }
      }

      await servers
      await services.sessionStores.flush()
      await services.projectStates.flush()
      // Dock applets run only while Theseus does, and quit before it so none asks the agent to start it again.
      let applets = services.appletProcesses.connectedFolders
      await services.appletProcesses.quitAll()
      await services.appletHistory.commitAll(applets)
      UserDefaults.standard.set(working, forKey: Self.resumeKey)
      UserDefaults.standard.set(waiting, forKey: Self.resumeWaitingKey)
      sender.reply(toApplicationShouldTerminate: true)
      // Kept until the reply, which exits the app.
      withExtendedLifetime(sheet) {}
    }

    return .terminateLater
  }

  private func runningLive() -> [LiveSession] { services.workspace.projects.flatMap(\.sessions).compactMap(\.live).filter(\.isRunning) }

  /// Closes the windows' terminals and stops the applet runners as the app exits.
  public func willTerminate() {
    for window in services.windows.all { window.closeTerminals() }

    services.windows.quick?.closeTerminals()
    services.applets.quit()
  }

  /// Continues the turns that quitting cut off once `firstScan` has found them, with the prompt and origin the desktop app sends, so the
  /// transcript shows it as a notice. A turn that was waiting on the user is told its request went unanswered, so Claude asks again rather
  /// than take a relaunch as consent.
  public func resumeQuitTurns(after firstScan: Task<Void, Never>) {
    let working = UserDefaults.standard.stringArray(forKey: Self.resumeKey) ?? []
    let waiting = UserDefaults.standard.stringArray(forKey: Self.resumeWaitingKey) ?? []
    UserDefaults.standard.removeObject(forKey: Self.resumeKey)
    UserDefaults.standard.removeObject(forKey: Self.resumeWaitingKey)
    guard !working.isEmpty || !waiting.isEmpty else { return }

    Task {
      await firstScan.value

      for session in working.compactMap(services.workspace.session) { resumeCutOffTurn(session) }

      for session in waiting.compactMap(services.workspace.session) { resumeCutOffTurn(session, prompt: Self.resumeWaitingPrompt) }
    }
  }

  /// Continues a turn cut off by a quit, or by a crash or force quit that left its CLI running.
  public func resumeCutOffTurn(_ session: Session, prompt: String = resumeWorkingPrompt) {
    Task {
      do {
        let live = try await services.workspace.open(session, configure: GeneralSettings.configureLaunch)
        try await live.send(prompt, initiator: .quitAutoResume)
      } catch {
        log.error("Could not resume \(session.id): \(error.localizedDescription)")
        let content = UNMutableNotificationContent()
        content.title = String(localized: .notificationResumeFailed)
        content.subtitle = session.title ?? session.lastPrompt ?? ""
        content.body = error.localizedDescription
        content.userInfo = ["session": session.id]
        await AppNotifications.post(content, what: "Resume failure notification")
      }
    }
  }

  /// The sheet shown on the front window while quitting waits for the `claude` processes and dev servers to stop.
  private func showSheet() -> NSWindow? {
    guard let parent = NSApp.mainWindow ?? NSApp.keyWindow ?? NSApp.orderedWindows.first(where: { $0.isVisible && $0.sheetParent == nil }) else { return nil }

    let spinner = NSProgressIndicator()
    spinner.style = .spinning
    spinner.controlSize = .large
    spinner.isIndeterminate = true
    spinner.startAnimation(nil)

    let label = NSTextField(labelWithString: String(localized: .quitClosing))
    label.font = .systemFont(ofSize: NSFont.systemFontSize(for: .large), weight: .semibold)

    let stack = NSStackView(views: [spinner, label])
    stack.orientation = .vertical
    stack.spacing = 12
    stack.edgeInsets = NSEdgeInsets(top: 28, left: 48, bottom: 28, right: 48)

    let sheet = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
    sheet.contentView = stack
    sheet.setContentSize(stack.fittingSize)
    parent.beginSheet(sheet)
    return sheet
  }
}

import AppKit
import UserNotifications

/// A click on a trigger run's notification opens the run's project in Theseus, since the agent has no window of its own.
final class NotificationClicks: NSObject, UNUserNotificationCenterDelegate {
  private let theseus: URL

  init(theseus: URL) { self.theseus = theseus }

  func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
    guard let project = response.notification.request.content.userInfo["project"] as? String else { return }

    let configuration = NSWorkspace.OpenConfiguration()

    configuration.activates = true

    do {
      _ = try await NSWorkspace.shared.open([URL(filePath: project, directoryHint: .isDirectory)], withApplicationAt: theseus, configuration: configuration)
    } catch {
      log.error("Theseus did not open \(project, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .sound] }
}

import AppKit
import StagehandShared

/// Shows the Private Desktop and takes its View menu commands. Its only view is the system's picture in picture window, fed frames
/// while it is live; while a setup check fails, Show Private Desktop opens the setup checklist's window instead.
@MainActor
final class DesktopPresenter: NSObject, NSMenuItemValidation {
  private let desktop: PrivateDesktop
  private let picture: DesktopPictureInPicture
  private var setup: DesktopSetupWindowController?
  private var stream: Task<Void, Never>?
  private var wasOn = false

  init(desktop: PrivateDesktop) {
    self.desktop = desktop
    picture = DesktopPictureInPicture(desktop: desktop)
    super.init()
    picture.onRestore = { NSApp.activate() }
    picture.onChange = { [weak self] in self?.streamWhileLive() }
    keepCurrent(self) { $0.followChecks() }
  }

  /// The last check passing closes an open setup window and starts the picture; a check failing ends the picture and shows which.
  private func followChecks() {
    guard desktop.isOn != wasOn else { return }

    wasOn = desktop.isOn

    if wasOn, setup?.window?.isVisible == true {
      setup?.close()
      picture.start()
    } else if !wasOn, picture.isLive {
      picture.stop()
      showSetup()
    }
  }

  private func showSetup() {
    let setup = setup ?? DesktopSetupWindowController(desktop: desktop)

    self.setup = setup
    setup.showWindow(nil)
  }

  /// Frames stream only while picture in picture is live.
  private func streamWhileLive() {
    guard picture.isLive else {
      stream?.cancel()
      stream = nil
      return
    }

    guard stream == nil else { return }

    stream = Task { [weak self, socket = desktop.socket] in
      do {
        for try await frame in Stagehand.stream(socket: socket) {
          guard let self, !Task.isCancelled else { return }

          picture.show(frame)
        }
      } catch {
        log.error("Private Desktop stream ended: \(error)")
      }

      // A cancelled stream was stopped on purpose; one that ended by itself starts again while the picture is still up.
      try? await Task.sleep(for: .seconds(1))
      guard let self, !Task.isCancelled else { return }

      stream = nil
      streamWhileLive()
    }
  }

  // MARK: Commands

  /// A conversation's desktop chip, and View > Show Private Desktop: the picture, or the setup checklist while a check fails.
  @objc func showPrivateDesktop(_ sender: Any?) {
    if desktop.isOn { return picture.start() }

    showSetup()
    Task { await desktop.check() }
  }

  @objc func togglePrivateDesktop(_ sender: Any?) {
    if picture.isLive { return picture.stop() }

    showPrivateDesktop(sender)
  }

  @objc func toggleDesktopTakeOver(_ sender: Any?) {
    desktop.isTakenByUser.toggle()
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    switch menuItem.action {
    case #selector(togglePrivateDesktop(_:)):
      menuItem.title = String(localized: picture.isLive ? .menuViewHidePrivateDesktop : .menuViewShowPrivateDesktop)
      return picture.isSupported
    case #selector(toggleDesktopTakeOver(_:)):
      menuItem.title = String(localized: desktop.isTakenByUser ? .menuViewHandBackPrivateDesktop : .menuViewTakeOverPrivateDesktop)
      return desktop.isOn
    default:
      return true
    }
  }
}

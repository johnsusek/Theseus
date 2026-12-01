import AVKit
import AppKit

/// The Private Desktop's only view: the system's picture in picture window. A live screen has nothing to pause, so the window's
/// pause button is Take Over and its play button hands the desktop back.
///
/// On macOS 26 picture in picture does not scale a sample buffer display layer: it mirrors the layer's whole window at one pixel
/// per pixel, from the bottom left corner, under an empty black overlay view (Apple bug FB22411168). So the frames go to a window of
/// their own that holds only the screen. It starts where the system will put the picture, so the picture appears in place, and while
/// picture in picture runs it is invisible and kept on the picture in picture window's content, with the overlay hidden by its class
/// name.
@MainActor
final class DesktopPictureInPicture: NSObject, AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate {
  private let desktop: PrivateDesktop
  private let screen = DesktopScreenView()
  private let source: NSWindow
  private var controller: AVPictureInPictureController?
  private var starting: Task<Void, Never>?
  private var panelChanges: [any NSObjectProtocol] = []
  /// The layer has shown a frame since `start`. Picture in picture sizes itself from the frame's dimensions, and with none yet it
  /// lays out with NaN and AppKit traps.
  private var hasFrame = false
  /// Wants frames: starting or running.
  private(set) var isLive = false
  /// Running and not on its way out, so the panel is where the system keeps it.
  private var isRunning = false
  /// Theseus is ending it, so its restore callback is not the user asking for Theseus.
  private var isStopping = false
  /// The user ended picture in picture with its restore button.
  var onRestore: (() -> Void)?
  /// Picture in picture started or stopped.
  var onChange: (() -> Void)?

  var isSupported: Bool { controller != nil }

  init(desktop: PrivateDesktop) {
    self.desktop = desktop
    source = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 270), styleMask: [.borderless], backing: .buffered, defer: false)
    super.init()
    source.isReleasedWhenClosed = false
    source.ignoresMouseEvents = true
    source.isExcludedFromWindowsMenu = true
    source.collectionBehavior = [.transient, .ignoresCycle]
    source.contentView = screen
    guard AVPictureInPictureController.isPictureInPictureSupported() else { return }

    let controller = AVPictureInPictureController(contentSource: .init(sampleBufferDisplayLayer: screen.displayLayer, playbackDelegate: self))
    controller.delegate = self
    controller.requiresLinearPlayback = true
    self.controller = controller

    // Take Over and Hand Back in the View menu change the pause button too.
    keepCurrent(self) { picture in
      _ = picture.desktop.isTakenByUser
      picture.controller?.invalidatePlaybackState()
    }
  }

  func show(_ frame: Data) {
    if isLive, screen.show(frame) { hasFrame = true }
  }

  /// Starts once the layer has shown a frame. Until then the source window waits unseen where the picture will be.
  func start() {
    guard let controller, !isLive, let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return }

    let last = UserDefaults.standard.string(forKey: DesktopPictureFrame.key).map(NSRectFromString)

    isLive = true
    isStopping = false
    hasFrame = false
    onChange?()
    source.setFrame(DesktopPictureFrame.start(last: last, screens: NSScreen.screens.map(\.frame), visible: visible, desktop: desktop.screen), display: false)
    source.alphaValue = 0
    source.orderFront(nil)

    // A cold stream takes the agent a moment to start.
    starting = Task { [weak self] in
      for _ in 0..<100 {
        guard let self, isLive, !Task.isCancelled else { return }

        if hasFrame {
          source.alphaValue = 1

          if controller.isPictureInPicturePossible { return controller.startPictureInPicture() }
        }

        try? await Task.sleep(for: .milliseconds(50))
      }

      log.error("Picture in picture never became possible.")
      self?.end()
    }
  }

  func stop() {
    isStopping = true

    if controller?.isPictureInPictureActive == true { controller?.stopPictureInPicture() } else { end() }
  }

  private func end() {
    starting?.cancel()
    panelChanges.forEach(NotificationCenter.default.removeObserver)
    panelChanges = []
    isLive = false
    isRunning = false
    source.orderOut(nil)
    // The last image stays: AVKit may lay out once more after it stops, and without an image its dimensions are zero.
    screen.displayLayer.sampleBufferRenderer.flush()
    onChange?()
  }

  /// The system's picture in picture window.
  private var panel: NSWindow? { NSApp.windows.first { String(describing: type(of: $0)).contains("PIPPanel") } }

  /// Keeps the hidden source window on the panel's content, remembers where that is for the next start, and hides the overlay the
  /// panel may have rebuilt.
  private func fitToPanel() {
    guard isRunning, let panel, let content = panel.contentView, !content.bounds.isEmpty else { return }

    let frame = panel.convertToScreen(content.convert(content.bounds, to: nil))

    source.setFrame(frame, display: true)
    UserDefaults.standard.set(NSStringFromRect(frame), forKey: DesktopPictureFrame.key)

    func hideOverlay(_ view: NSView) {
      if String(describing: type(of: view)) == "AVPictureInPictureCALayerHostView" { view.isHidden = true }
      view.subviews.forEach(hideOverlay)
    }

    hideOverlay(content)
  }

  // MARK: Delegate

  nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
    MainActor.assumeIsolated {
      // Hidden again while it was starting.
      guard isLive else {
        self.controller?.stopPictureInPicture()
        return
      }

      isRunning = true
      source.alphaValue = 0
      fitToPanel()

      if let panel, let content = panel.contentView {
        let follow: @Sendable (Notification) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.fitToPanel() } }

        content.postsFrameChangedNotifications = true
        panelChanges = [
          NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: content, queue: .main, using: follow),
          NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: panel, queue: .main, using: follow)
        ]
      }

      // The panel builds its view tree after it starts.
      Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(100))
        self?.fitToPanel()
      }

      onChange?()
    }
  }

  /// The panel may animate away from here on, and that is not where the system keeps it.
  nonisolated func pictureInPictureControllerWillStopPictureInPicture(_ controller: AVPictureInPictureController) {
    MainActor.assumeIsolated { isRunning = false }
  }

  nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
    MainActor.assumeIsolated { end() }
  }

  nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: any Error) {
    MainActor.assumeIsolated {
      log.error("Picture in picture did not start: \(error.localizedDescription)")
      end()
    }
  }

  nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
    MainActor.assumeIsolated {
      if !isStopping { onRestore?() }
    }

    completionHandler(true)
  }

  nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
    MainActor.assumeIsolated { desktop.isTakenByUser = !playing }
  }

  // A live screen has no timeline to scrub.
  nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange { CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity) }

  nonisolated func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool { MainActor.assumeIsolated { desktop.isTakenByUser } }

  nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

  nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, skipByInterval skipInterval: CMTime, completion completionHandler: @escaping () -> Void) {
    completionHandler()
  }
}

import AppKit
import ClaudeEngine
import ClaudeWorkspace
import ConversationKit
import CoreMotion
import Observation
import TheseusCore

/// Answers the permission card on screen from head movement in AirPods: two nods allow it and two shakes deny it, and after the first
/// nod or shake the card shows the button the gesture would press as pressed. Motion is read only while the setting is on, Theseus is
/// the active app and some conversation waits on a permission request, and a gesture answers only the oldest request of the
/// conversation shown in the key window, with its card in view. Plans, questions and requests to switch the permission mode take no
/// gesture. AirPods send motion to the device they play audio for, so nothing arrives while the Mac's sound output is something else.
@MainActor @Observable
public final class HeadGestureMonitor {
  private typealias Target = (cards: TranscriptAttachments, request: PermissionRequest)

  @ObservationIgnored private let workspace: Workspace
  @ObservationIgnored private let motion = CMHeadphoneMotionManager()
  @ObservationIgnored private var detector = HeadGestureDetector()
  @ObservationIgnored private var isReading = false
  /// The request the detector's samples were read under. A nod that began under another request, or under none, answers nothing.
  @ObservationIgnored private var watched: String?
  /// The card that shows a gesture under way, by the cards that hold it and its request's id.
  @ObservationIgnored private var leaning: (cards: TranscriptAttachments, requestId: String)?
  /// Observation sees neither change, so the app's activation and the samples read them again.
  private var isActive = NSApp.isActive
  private var access = CMHeadphoneMotionManager.authorizationStatus()

  /// False on a Mac that cannot read headphone motion.
  public var isAvailable: Bool { motion.isDeviceMotionAvailable }

  /// The request a gesture would answer now, of the conversation on screen in the key window. The history page and the other lenses
  /// cover its card, and a prompt being edited or rewound leaves the transcript no requests.
  private var target: Target? {
    guard NSApp.isActive, let controller = NSApp.target(forAction: #selector(ConversationController.allowRequest(_:))) as? ConversationController, controller.window?.isKeyWindow == true,
          !controller.showsHistory, controller.lens == .transcript, let request = controller.content.transcript.cards.permissionRequestInView else { return nil }

    return (controller.content.transcript.cards, request)
  }

  init(workspace: Workspace) { self.workspace = workspace }

  /// Follows the setting, the app's activation and the waiting requests from here on.
  public func start() {
    for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
      Task { [weak self] in
        for await _ in NotificationCenter.default.notifications(named: name) {
          guard let self else { return }

          isActive = NSApp.isActive
          access = CMHeadphoneMotionManager.authorizationStatus()
        }
      }
    }

    keepCurrent(self) { $0.update() }
  }

  /// The switch in Settings. With motion access refused there is nothing to turn on: `update` turns the setting off again, which
  /// brings the switch back, and this says where to allow access.
  public func toggle() {
    let settings = GeneralSettings.shared
    settings.headGestures.toggle()
    access = CMHeadphoneMotionManager.authorizationStatus()
    guard settings.headGestures, access == .denied || access == .restricted else { return }

    let alert = NSAlert()
    alert.messageText = String(localized: .settingsHeadGesturesDeniedTitle)
    alert.informativeText = String(localized: .settingsHeadGesturesDeniedText)
    alert.addButton(withTitle: String(localized: .settingsHeadGesturesOpenSettings))
    alert.addButton(withTitle: String(localized: .commonCancel))

    Task {
      let response = if let window = NSApp.keyWindow { await alert.beginSheetModal(for: window) } else { alert.runModal() }
      guard response == .alertFirstButtonReturn, let pane = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Motion") else { return }

      NSWorkspace.shared.open(pane)
    }
  }

  /// Starts reading motion while a gesture could answer a request, and stops otherwise.
  private func update() {
    let settings = GeneralSettings.shared

    // With access refused nothing would ever arrive, so the switch in Settings goes back to off.
    if settings.headGestures, access == .denied || access == .restricted { settings.headGestures = false }

    let isWaiting = settings.headGestures && isActive && workspace.projects.flatMap(\.sessions).contains { $0.request.map(RequestKind.init) == .permission }
    // While access is undecided reading starts at once, so the system asks when the setting is turned on and not at the first card.
    let reads = settings.headGestures && (isWaiting || access == .notDetermined)
    guard reads != isReading else { return }

    isReading = reads
    watched = nil
    lean(nil, on: nil)
    guard reads else { return motion.stopDeviceMotionUpdates() }

    motion.startDeviceMotionUpdates(to: .main) { [weak self] motion, error in
      let sample = motion.map { HeadGestureDetector.Sample(time: $0.timestamp, pitch: $0.attitude.pitch, yaw: $0.attitude.yaw) }
      let failure = error.map { String(describing: $0) }
      MainActor.assumeIsolated { self?.take(sample, failure: failure) }
    }
  }

  private func take(_ sample: HeadGestureDetector.Sample?, failure: String?) {
    guard let sample else {
      log.error("Head motion not read: \(failure ?? "no sample", privacy: .public)")
      access = CMHeadphoneMotionManager.authorizationStatus()
      return
    }

    if access == .notDetermined { access = CMHeadphoneMotionManager.authorizationStatus() }

    let target = target

    if target?.request.requestId != watched {
      watched = target?.request.requestId
      detector = HeadGestureDetector()
    }

    guard let target else { return lean(nil, on: nil) }
    guard let gesture = detector.take(sample) else { return lean(detector.started, on: target) }

    log.notice("A head \(gesture == .nod ? "nod allowed" : "shake denied", privacy: .public) request \(target.request.requestId, privacy: .public)")
    // The button stays pressed while its card fades out, as the card answers a click.
    lean(gesture, on: target)
    leaning = nil
    target.cards.answerOldestRequest(allow: gesture == .nod)
    // System Settings calls these Jump and Pebble.
    NSSound(named: gesture == .nod ? "Frog" : "Bottle")?.play()
  }

  /// Shows `gesture` under way on the card of `target`, and takes an earlier one off the card that showed it.
  private func lean(_ gesture: HeadGesture?, on target: Target?) {
    if let leaning, gesture == nil || leaning.requestId != target?.request.requestId || leaning.cards !== target?.cards {
      leaning.cards.lean(nil, onRequest: leaning.requestId)
      self.leaning = nil
    }

    guard let gesture, let target else { return }

    target.cards.lean(gesture == .nod, onRequest: target.request.requestId)
    leaning = (target.cards, target.request.requestId)
  }
}

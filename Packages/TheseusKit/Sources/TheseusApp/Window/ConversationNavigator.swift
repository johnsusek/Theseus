import AppKit
import ConversationKit
import Observation
import TheseusCore

/// The conversations a window has shown, as a back and forward list, and the commands and gestures that move through it: Back and
/// Forward, their toolbar menus, the mouse's back and forward buttons and swipes over the conversation. The window controller puts the
/// conversation it lands on on screen.
@MainActor @Observable
final class ConversationNavigator: NSObject, NSMenuItemValidation, NSToolbarItemValidation {
  private var history = NavigationHistory<ConversationController>()
  /// Conversations that left the forward history with unsaved Viewer edits.
  private var drafts: [ConversationController] = []
  /// Puts the conversation the history lands on on screen.
  @ObservationIgnored var onPresent: (ConversationController) -> Void = { _ in }
  /// The history has nothing left to show.
  @ObservationIgnored var onEmpty: () -> Void = {}
  @ObservationIgnored private weak var window: NSWindow?
  private unowned let slot: ConversationSlot
  @ObservationIgnored private var inputMonitor: Any?

  var current: ConversationController? { history.current }
  var conversations: [ConversationController] { history.unique + drafts }
  private var canGoBack: Bool { !history.back.isEmpty }
  private var canGoForward: Bool { !history.forward.isEmpty }

  init(window: NSWindow, slot: ConversationSlot) {
    self.window = window
    self.slot = slot
    super.init()
    inputMonitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseUp, .swipe, .scrollWheel]) { [weak self] event in
      // Local monitors run on the main thread.
      nonisolated(unsafe) let incoming = event
      let handled = MainActor.assumeIsolated { self?.navigate(incoming) ?? false }
      return handled ? nil : event
    }
  }

  /// Shows `conversation` as the newest entry in the history, adding it to the window when it is new here.
  /// A conversation dropped from the forward history stays open while it has unsaved Viewer edits.
  func show(_ conversation: ConversationController) {
    let before = history.unique
    drafts.removeAll { $0 === conversation }
    history.visit(conversation)
    onPresent(conversation)

    for dropped in before where !history.entries.contains(where: { $0 === dropped }) {
      if dropped.viewer.drafts.hasUnsaved { drafts.append(dropped) } else { dropped.close() }
    }
  }

  /// Takes `conversation` out of the window and its history.
  func remove(_ conversation: ConversationController) {
    let wasCurrent = conversation === current

    drafts.removeAll { $0 === conversation }
    history.remove(conversation)

    guard wasCurrent else { return }

    // The entry before the removed one is now current but not yet on screen.
    guard let current else { return leave() }

    onPresent(current)
  }

  /// Shows the nearest conversation behind the one on screen, else ahead of it, else the blank one.
  private func leave() {
    guard let position = history.back.first ?? history.forward.first else { return onEmpty() }

    go(to: position)
  }

  private func go(to position: Int) {
    history.move(to: position)

    if let current { onPresent(current) }
  }

  /// Conversation > Back and the toolbar's Back. Cmd-[ reaches a web page instead while it has focus.
  @objc func goBack(_ sender: Any?) {
    if let position = history.back.first { go(to: position) }
  }

  @objc func goForward(_ sender: Any?) {
    if let position = history.forward.first { go(to: position) }
  }

  /// An item of the Back or Forward button's menu.
  @objc func goToHistoryEntry(_ sender: NSMenuItem) { go(to: sender.tag) }

  /// The conversations a press on Back or Forward lists, nearest first.
  func historyItems(forward: Bool) -> [NSMenuItem] {
    let positions = forward ? history.forward : history.back

    return positions.map { position in
      let item = NSMenuItem(title: history.entries[position].conversationTitle, action: #selector(goToHistoryEntry(_:)), keyEquivalent: "")
      item.target = self
      item.tag = position
      return item
    }
  }

  /// The window is closing: the history empties and the mouse and swipes stop reaching it.
  func close() {
    history = NavigationHistory()
    drafts.removeAll()

    if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }

    inputMonitor = nil
  }

  /// The mouse's back and forward buttons, and swipes over the conversation, which the window takes when this returns true. Over the
  /// Viewer they take its Back and Forward, which go back and forward in a web page first, also in the Viewer window.
  private func navigate(_ event: NSEvent) -> Bool {
    guard let source = event.window, source === window || source === current?.viewer.viewController.view.window, let content = source.contentView, let hit = content.hitTest(event.locationInWindow) else { return false }

    switch event.type {
    case .otherMouseUp:
      guard event.buttonNumber == 3 || event.buttonNumber == 4 else { return false }

      let back = event.buttonNumber == 3

      if let viewer = current?.viewer, hit.isDescendant(of: viewer.viewController.view) {
        if back { viewer.viewerBack(nil) } else { viewer.viewerForward(nil) }

        return true
      }

      guard source === window else { return false }

      if back { goBack(nil) } else { goForward(nil) }

      return true
    case .swipe:
      if let viewer = current?.viewer, hit.isDescendant(of: viewer.viewController.view), event.deltaX != 0 {
        if event.deltaX > 0 { viewer.viewerBack(nil) } else { viewer.viewerForward(nil) }

        return true
      }

      guard let current, hit.isDescendant(of: current.content), event.deltaX != 0 else { return false }

      if event.deltaX > 0 { goBack(nil) } else { goForward(nil) }

      return true
    case .scrollWheel:
      return trackSwipe(event, over: hit)
    default:
      return false
    }
  }

  /// Follows a horizontal two-finger swipe over the conversation, when the system setting allows it and nothing under the pointer
  /// scrolls sideways, and goes back or forward once the swipe completes. The conversation slides with the swipe, off the one Back
  /// goes to or under the one Forward brings in, unless the system reduces motion. Over the Viewer the swipe is the Viewer's.
  private func trackSwipe(_ event: NSEvent, over hit: NSView) -> Bool {
    guard event.phase == .began, NSEvent.isSwipeTrackingFromScrollEventsEnabled, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else { return false }

    let scrollsSideways = { (top: NSView) in
      var view: NSView? = hit

      while let candidate = view, candidate !== top {
        if let scroll = candidate as? NSScrollView, let document = scroll.documentView, document.frame.width > scroll.contentView.bounds.width { return true }

        view = candidate.superview
      }

      return false
    }

    if let viewer = current?.viewer, hit.isDescendant(of: viewer.viewController.view) {
      return !scrollsSideways(viewer.viewController.view) && viewer.trackSwipe(event)
    }

    guard let current, hit.isDescendant(of: current.content), canGoBack || canGoForward, !scrollsSideways(current.content) else { return false }

    let slides = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    event.trackSwipeEvent(options: [.lockDirection, .clampGestureAmount], dampenAmountThresholdMin: canGoForward ? -1 : 0, max: canGoBack ? 1 : 0) { [weak self] amount, _, isComplete, _ in
      MainActor.assumeIsolated {
        guard let self else { return }

        let history = self.history
        let positions = amount > 0 ? history.back : history.forward

        if slides, amount != 0, let position = positions.first { self.slot.beginSwipe(to: history.entries[position].content, isBack: amount > 0) }

        self.slot.swipe(amount)
        guard isComplete else { return }

        self.slot.endSwipe(keepsPicture: abs(amount) >= 1)

        if amount >= 1 { self.goBack(nil) } else if amount <= -1 { self.goForward(nil) }
      }
    }

    return true
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    switch menuItem.action {
    case #selector(goBack(_:)): canGoBack
    case #selector(goForward(_:)): canGoForward
    default: true
    }
  }

  func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
    switch item.action {
    case #selector(goBack(_:)): canGoBack
    case #selector(goForward(_:)): canGoForward
    default: true
    }
  }
}

import AppKit
import SwiftUI

/// Shows the menu bar's commands over the key window after Command, Option or Control is held alone for a second.
/// Before it shows, any key, click, scroll or other modifier cancels it, so shortcuts, Command-click and Command-drag never show it.
/// Once shown it stays until Escape, a key, a click outside it, or a command run from it.
@MainActor
final class MenuOverlay {
  private var panel: NSPanel?
  private var pending: Task<Void, Never>?
  private var lastFlags: NSEvent.ModifierFlags = []
  private let held = HeldModifiers()
  private var monitor: Any?
  private var isShown: Bool { panel?.isVisible ?? false }

  func start() {
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { [weak self] event in
      // Local monitors run on the main thread.
      nonisolated(unsafe) let incoming = event
      let used = MainActor.assumeIsolated { self?.handle(incoming) ?? false }
      return used ? nil : event
    }
    NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.dismiss() }
    }
  }

  /// Returns true when the event closed the overlay and should go no further (Escape).
  private func handle(_ event: NSEvent) -> Bool {
    if event.type == .flagsChanged {
      modifiersChanged(event)
      return false
    }

    pending?.cancel()

    guard isShown, event.window !== panel else { return false }

    dismiss()
    return event.type == .keyDown && event.keyCode == 53
  }

  private func modifiersChanged(_ event: NSEvent) {
    let flags = event.modifierFlags.intersection([.command, .option, .control, .shift, .function])
    let wasEmpty = lastFlags.isEmpty
    lastFlags = flags

    if !flags.isEmpty { held.flags = flags }

    guard !isShown else { return }

    pending?.cancel()

    guard wasEmpty, [.command, .option, .control].contains(flags), GeneralSettings.shared.showsMenuOverlay else { return }

    pending = Task { [weak self] in
      try? await Task.sleep(for: .seconds(1))

      guard !Task.isCancelled else { return }

      self?.show()
    }
  }

  private func dismiss() {
    pending?.cancel()
    pending = nil
    panel?.orderOut(nil)
  }

  private func show() {
    guard let menuBar = NSApp.mainMenu, NSApp.isActive, NSApp.modalWindow == nil else { return }

    let window = NSApp.keyWindow ?? NSApp.mainWindow

    guard let screen = window?.screen ?? NSScreen.main else { return }

    let visible = screen.visibleFrame.insetBy(dx: 20, dy: 20)
    let sections = menuSections(menuBar)

    guard !sections.isEmpty else { return }

    let view = MenuOverlayView(columns: MenuOverlayView.columns(sections, fitting: visible.width), held: held) { [weak self] item in
      self?.dismiss()

      guard let menu = item.menu else { return }

      menu.performActionForItem(at: menu.index(of: item))
    }
    let host = FirstClickHostingView(rootView: view)
    let fitting = host.fittingSize
    // Taller than the screen, the view switches to its scrolling layout, so the panel's frame must not follow the view's size.
    host.sizingOptions = []
    let size = NSSize(width: min(fitting.width, visible.width), height: min(fitting.height, visible.height))
    let anchor = window?.frame ?? visible
    let origin = NSPoint(x: min(max(anchor.midX - size.width / 2, visible.minX), visible.maxX - size.width), y: min(max(anchor.midY - size.height / 2, visible.minY), visible.maxY - size.height))
    let panel = panel ?? makePanel()
    panel.contentView = host
    panel.setFrame(NSRect(origin: origin, size: size), display: true)
    panel.orderFrontRegardless()
    self.panel = panel
  }

  private func makePanel() -> NSPanel {
    let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.level = .floating
    panel.hidesOnDeactivate = true
    panel.isReleasedWhenClosed = false
    panel.collectionBehavior = [.transient, .fullScreenAuxiliary, .moveToActiveSpace]
    return panel
  }
}

/// The panel never becomes key, so its rows take the first click instead of spending it on activation.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

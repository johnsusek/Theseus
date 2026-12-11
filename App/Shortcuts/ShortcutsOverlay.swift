import AppKit
import SwiftUI

/// Shows every menu shortcut over the key window while Command is held alone for a second.
/// Any key, click, scroll or other modifier cancels it, so Command shortcuts, Command-click and Command-drag never show it.
@MainActor
final class ShortcutsOverlay {
  private var panel: NSPanel?
  private var pending: Task<Void, Never>?
  private var lastFlags: NSEvent.ModifierFlags = []
  private var monitor: Any?

  func start() {
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { [weak self] event in
      // Local monitors run on the main thread.
      nonisolated(unsafe) let incoming = event
      MainActor.assumeIsolated { self?.handle(incoming) }
      return event
    }
    NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.dismiss() }
    }
  }

  private func handle(_ event: NSEvent) {
    guard event.type == .flagsChanged else { return dismiss() }

    let flags = event.modifierFlags.intersection([.command, .option, .control, .shift, .function])
    let wasEmpty = lastFlags.isEmpty
    lastFlags = flags
    dismiss()

    guard flags == .command, wasEmpty, GeneralSettings.shared.showsShortcutsOnHold else { return }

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

    let visible = screen.visibleFrame
    let sections = shortcutSections(menuBar)

    guard !sections.isEmpty else { return }

    let host = NSHostingView(rootView: ShortcutsView(columns: ShortcutsView.columns(sections, fitting: visible.width)))
    let size = host.fittingSize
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
    panel.ignoresMouseEvents = true
    panel.hidesOnDeactivate = true
    panel.isReleasedWhenClosed = false
    panel.collectionBehavior = [.transient, .fullScreenAuxiliary, .moveToActiveSpace]
    return panel
  }
}

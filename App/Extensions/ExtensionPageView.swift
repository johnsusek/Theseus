import AppKit
import SwiftUI
import TheseusCore

/// Holds an extension's view in a Viewer tab. A fixed size from resize_window shows centered at the top, scaled down to fit; events and
/// drawing scale with it, since the holder's bounds keep the fixed size. A failed build lays its errors over the running view.
final class ExtensionPageView: NSView {
  enum Status: Equatable {
    /// The first build is running, so there is nothing to show yet.
    case building
    case running
    case errors([CompilerDiagnostic], output: String)
    case stopped(title: String, detail: String)
  }

  var status = Status.building {
    didSet { if status != oldValue { showStatus() } }
  }
  /// Opens a source file at a line of a compiler error.
  var onOpen: (URL, Int?) -> Void = { _, _ in }
  var menuItems: () -> [NSMenuItem] = { [] }
  /// A fixed size for the extension's view, which the tab scales down to fit; nil fills the tab.
  var viewport: NSSize? {
    didSet { needsLayout = true }
  }
  /// What the extension's view sits in, sized in its own points.
  let holder = Backdrop()
  private(set) var hosting: NSHostingView<AnyView>?
  private let spinner = NSProgressIndicator()
  private let notice = ExtensionNotice()

  /// The view's size in its own points.
  var contentSize: NSSize { viewport ?? bounds.size }

  init(identifier: String) {
    super.init(frame: .zero)

    holder.wantsLayer = true
    addSubview(holder)
    spinner.style = .spinning
    spinner.controlSize = .small
    spinner.isDisplayedWhenStopped = false

    for view in [spinner, notice] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }

    NSLayoutConstraint.activate([
      spinner.centerXAnchor.constraint(equalTo: centerXAnchor), spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
      notice.leadingAnchor.constraint(equalTo: leadingAnchor), notice.trailingAnchor.constraint(equalTo: trailingAnchor),
      notice.topAnchor.constraint(equalTo: topAnchor), notice.bottomAnchor.constraint(equalTo: bottomAnchor)
    ])

    notice.onOpen = { [unowned self] file, line in onOpen(file, line) }
    // The tools find the extension's elements under this one through the accessibility client API.
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel(String(localized: .extensionLabel))
    setAccessibilityIdentifier(identifier)
    showStatus()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ExtensionPageView is built in code") }

  /// Shows a new root view, in the hosting view already there when there is one.
  func show(_ root: AnyView) {
    if let hosting { return hosting.rootView = root }

    let hosting = NSHostingView(rootView: root)

    // The tab sets the size; the view's own wishes would resize the Viewer.
    hosting.sizingOptions = []
    hosting.autoresizingMask = [.width, .height]
    hosting.frame = holder.bounds
    holder.addSubview(hosting)
    self.hosting = hosting
  }

  /// Removes the extension's view, so none of its code runs here.
  func clear() {
    hosting?.removeFromSuperview()
    hosting = nil
  }

  override func layout() {
    super.layout()

    guard let viewport, bounds.width > 0, bounds.height > 0 else {
      holder.frame = bounds
      holder.bounds = NSRect(origin: .zero, size: bounds.size)
      return
    }

    let fit = min(1, bounds.width / viewport.width, bounds.height / viewport.height)
    let size = NSSize(width: (viewport.width * fit).rounded(), height: (viewport.height * fit).rounded())

    holder.frame = NSRect(x: ((bounds.width - size.width) / 2).rounded(), y: bounds.height - size.height, width: size.width, height: size.height)
    holder.bounds = NSRect(origin: .zero, size: viewport)
    hosting?.frame = holder.bounds
  }

  private func showStatus() {
    switch status {
    case .building:
      notice.isHidden = true
      spinner.startAnimation(nil)
    case .running:
      notice.isHidden = true
      spinner.stopAnimation(nil)
    case .errors(let diagnostics, let output):
      spinner.stopAnimation(nil)
      notice.show(errors: diagnostics, output: output)
    case .stopped(let title, let detail):
      spinner.stopAnimation(nil)
      notice.show(title: title, detail: detail)
    }
  }

  /// A right click the extension's view does not take shows the item's menu.
  override func menu(for event: NSEvent) -> NSMenu? {
    let menu = NSMenu()

    menu.items = menuItems()
    return menu.items.isEmpty ? nil : menu
  }

  /// A picture of the extension's view as it is now, in its own points.
  var picture: NSImage? {
    guard holder.bounds.width >= 1, holder.bounds.height >= 1, let bitmap = holder.bitmapImageRepForCachingDisplay(in: holder.bounds) else { return nil }

    holder.cacheDisplay(in: holder.bounds, to: bitmap)

    let image = NSImage(size: holder.bounds.size)

    image.addRepresentation(bitmap)
    return image
  }
}

/// Draws the window's background behind the extension's view, which a picture of the view would otherwise leave out.
final class Backdrop: NSView {
  override var wantsUpdateLayer: Bool { true }

  override func updateLayer() { layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor }

  override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}

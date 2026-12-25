import AppKit

/// A project window's sidebar column, or the sidebar window's content: holds a project window's sidebar while it shows there.
final class SidebarSlot: NSViewController {
  private(set) weak var container: SidebarContainer?
  /// What the sidebar window shows while it holds no sidebar.
  private let watermark = NSImageView()
  private let showsWatermark: Bool
  /// The sidebar window's slot, whose picker and filter bar use small controls.
  private let isCompact: Bool

  init(showsWatermark: Bool = false, isCompact: Bool = false) {
    self.showsWatermark = showsWatermark
    self.isCompact = isCompact
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SidebarSlot is built in code") }

  override func loadView() {
    view = NSView()
    watermark.image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: nil)
    watermark.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 72, weight: .ultraLight)
    watermark.contentTintColor = .quaternaryLabelColor
    watermark.setAccessibilityElement(false)
    watermark.translatesAutoresizingMaskIntoConstraints = false
    watermark.isHidden = !showsWatermark
    view.addSubview(watermark)

    NSLayoutConstraint.activate([
      watermark.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
      watermark.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor)
    ])
  }

  /// Takes `container` from wherever it was, or empties the slot for nil. A sidebar another slot took since stays there.
  func show(_ container: SidebarContainer?) {
    loadViewIfNeeded()
    guard container !== self.container || container?.parent !== self else { return }

    if let held = self.container, held.parent === self {
      held.view.removeFromSuperview()
      held.removeFromParent()
    }

    self.container = container
    watermark.isHidden = !showsWatermark || container != nil
    guard let container else { return }

    container.removeFromParent()
    container.isCompact = isCompact
    addChild(container)
    container.view.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(container.view)

    NSLayoutConstraint.activate([
      container.view.topAnchor.constraint(equalTo: view.topAnchor),
      container.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      container.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      container.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
    ])
  }
}

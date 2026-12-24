import AppKit
import ClaudeWorkspace
import ConversationKit
import TheseusCore

/// An applet's Claude panel: shaped like the quick conversation, but it never activates Theseus, so typing in it leaves the applet the
/// active app and the menu bar the applet's. It floats over the applet, becomes key and never main, and hides on Esc when `hidesOnEscape`
/// allows it. It shows while Theseus is hidden, as it is when an applet started it.
final class AppletPanel: NSPanel {
  var hidesOnEscape: () -> Bool = { false }
  /// Esc or the close button hid the panel.
  var onHide: () -> Void = {}

  init() {
    super.init(contentRect: NSRect(x: 0, y: 0, width: 480, height: 600), styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
    isFloatingPanel = true
    hidesOnDeactivate = false
    canHide = false
    becomesKeyOnlyIfNeeded = false
    titlebarAppearsTransparent = true
    titleVisibility = .hidden
    collectionBehavior.formUnion([.fullScreenAuxiliary, .moveToActiveSpace])
  }

  override var canBecomeKey: Bool { true }

  override var canBecomeMain: Bool { false }

  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, event.keyCode == 53, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty, hidesOnEscape() { return onHide() }

    super.sendEvent(event)
  }
}

/// Each applet's panel, by library id, made the first time it shows and kept for the launch. A panel shows when the person presses the
/// applet's Claude button, when an empty applet connects and when one of the applet's conversations asks a question. It hides on Esc and the
/// close button, and while another app is in front, which the applet's shell reports, since Theseus reads as active the whole time.
@MainActor
final class AppletPanels {
  private unowned let services: AppServices
  private var panels: [String: ProjectWindowController] = [:]
  /// The panels the person has not hidden, which come back when their applet is active again.
  private var wanted: Set<String> = []
  /// Each applet's last reported key window frame and whether it is active, by library id.
  private var applets: [String: (active: Bool, frame: NSRect)] = [:]

  init(services: AppServices) { self.services = services }

  var controllers: [ProjectWindowController] { Array(panels.values) }

  /// The applet's panel, made with its newest conversation, or a blank one, the first time.
  func panel(for folder: URL) -> ProjectWindowController {
    let folder = folder.standardizedFileURL
    let id = AppletBundle.id(of: folder)

    if let panel = panels[id] { return panel }

    let host = ProjectWindowController(services: services, project: folder, style: .appletPanel(id))
    let newest = host.workspaceProject?.rootSessions.filter { $0.agent == nil && !$0.isArchived }.max { $0.updatedAt < $1.updatedAt }

    (host.window as? AppletPanel)?.onHide = { [weak self] in self?.hide(id) }
    panels[id] = host
    host.navigator.show(ConversationController(host: host, session: newest))
    return host
  }

  /// Shows the applet's panel and gives it the keyboard; the first time beside `frame`, the applet's key window.
  func show(_ folder: URL, beside frame: NSRect? = nil) {
    let id = AppletBundle.id(of: folder)
    let panel = panel(for: folder)

    wanted.insert(id)
    panel.openPanel(beside: frame ?? applets[id]?.frame ?? .zero)
    services.appletSessions.refreshCard(for: folder)
  }

  /// Esc or the close button: the panel stays hidden until it is asked for again.
  func hide(_ id: String) {
    wanted.remove(id)
    panels[id]?.window?.orderOut(nil)
  }

  /// The shell's report: the panel follows its applet to the front and away.
  func activated(_ folder: URL, active: Bool, frame: NSRect) {
    let id = AppletBundle.id(of: folder)

    applets[id] = (active, frame.isEmpty ? applets[id]?.frame ?? .zero : frame)

    guard let window = panels[id]?.window else { return }

    if !active { return window.orderOut(nil) }

    if wanted.contains(id), !window.isVisible { window.orderFrontRegardless() }
  }

  /// The applet's process ended, so its panel goes with it until the applet opens again.
  func ended(_ folder: URL) {
    let id = AppletBundle.id(of: folder)

    applets[id] = nil
    panels[id]?.window?.orderOut(nil)
  }

  /// The applet's panel, if it was made.
  func open(for folder: URL) -> ProjectWindowController? { panels[AppletBundle.id(of: folder.standardizedFileURL)] }
}

/// A card under a panel's title bar for something that waits on the person's click: capabilities the applet's manifest added, which the
/// applet runs without until then, or a trigger Claude wrote or changed, which never runs until it is approved. Each kind has one card.
@MainActor
enum AppletPanelCard {
  enum Kind: String {
    case grant = "applet-grant-card"
    case trigger = "applet-trigger-card"

    var symbol: String {
      switch self {
      case .grant: "lock.open"
      case .trigger: "bolt"
      }
    }
  }

  /// Shows `lines` and a button titled `button` in the panel, or takes the card of that kind away when there are no lines.
  static func show(_ kind: Kind, _ lines: [String], button: String, in panel: ProjectWindowController, action: @escaping () -> Void) {
    guard let window = panel.window else { return }

    let identifier = NSUserInterfaceItemIdentifier(kind.rawValue)

    if let index = window.titlebarAccessoryViewControllers.firstIndex(where: { $0.view.identifier == identifier }) { window.removeTitlebarAccessoryViewController(at: index) }

    guard !lines.isEmpty else { return }

    let text = NSTextField(wrappingLabelWithString: lines.joined(separator: "\n"))
    let control = NSButton(title: button, target: nil, action: nil)
    let icon = NSImageView(image: NSImage(systemSymbolName: kind.symbol, accessibilityDescription: nil) ?? NSImage())
    let row = NSStackView(views: [icon, text, control])
    let controller = Card()

    controller.action = action
    text.isSelectable = true
    text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    control.target = controller
    control.action = #selector(Card.pressed(_:))
    row.identifier = identifier
    row.alignment = .centerY
    row.spacing = 8
    row.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
    controller.view = row
    controller.layoutAttribute = .bottom
    window.addTitlebarAccessoryViewController(controller)
  }

  /// The window keeps its accessories, so the card's controller holds the button's action.
  private final class Card: NSTitlebarAccessoryViewController {
    var action: () -> Void = {}

    @objc func pressed(_ sender: Any?) { action() }
  }
}

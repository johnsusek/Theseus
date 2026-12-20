import AppKit
import ClaudeWorkspace
import TheseusCore

/// An app's Claude panel: shaped like the quick conversation, but it never activates Theseus, so typing in it leaves the app the
/// active app and the menu bar the app's. It floats over the app, becomes key and never main, and hides on Esc when `hidesOnEscape`
/// allows it.
final class AppPanel: NSPanel {
  var hidesOnEscape: () -> Bool = { false }
  /// Esc or the close button hid the panel.
  var onHide: () -> Void = {}

  init() {
    super.init(contentRect: NSRect(x: 0, y: 0, width: 480, height: 600), styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
    isFloatingPanel = true
    hidesOnDeactivate = false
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

/// Each app's panel, by library id, made the first time it shows and kept for the launch. A panel shows when the person presses the
/// app's Claude button, when an empty app connects and when one of the app's conversations asks a question. It hides on Esc and the
/// close button, and while another app is in front, which the app's shell reports, since Theseus reads as active the whole time.
@MainActor
final class AppPanels {
  private unowned let app: AppDelegate
  private var panels: [String: ProjectWindowController] = [:]
  /// The panels the person has not hidden, which come back when their app is active again.
  private var wanted: Set<String> = []
  /// Each app's last reported key window frame and whether it is active, by library id.
  private var apps: [String: (active: Bool, frame: NSRect)] = [:]

  init(app: AppDelegate) { self.app = app }

  var controllers: [ProjectWindowController] { Array(panels.values) }

  /// The app's panel, made with its newest conversation, or a blank one, the first time.
  func panel(for folder: URL) -> ProjectWindowController {
    let folder = folder.standardizedFileURL
    let id = AppBundle.id(of: folder)

    if let panel = panels[id] { return panel }

    let host = ProjectWindowController(app: app, project: folder, style: .appPanel(id))
    let newest = host.workspaceProject?.rootSessions.filter { $0.agent == nil && !$0.isArchived }.max { $0.updatedAt < $1.updatedAt }

    (host.window as? AppPanel)?.onHide = { [weak self] in self?.hide(id) }
    panels[id] = host
    host.show(ConversationController(app: app, host: host, session: newest))
    return host
  }

  /// Shows the app's panel and gives it the keyboard; the first time beside `frame`, the app's key window.
  func show(_ folder: URL, beside frame: NSRect? = nil) {
    let id = AppBundle.id(of: folder)
    let panel = panel(for: folder)

    wanted.insert(id)
    panel.openPanel(beside: frame ?? apps[id]?.frame ?? .zero)
    app.appSessions.refreshCard(for: folder)
  }

  /// Esc or the close button: the panel stays hidden until it is asked for again.
  func hide(_ id: String) {
    wanted.remove(id)
    panels[id]?.window?.orderOut(nil)
  }

  /// The shell's report: the panel follows its app to the front and away.
  func activated(_ folder: URL, active: Bool, frame: NSRect) {
    let id = AppBundle.id(of: folder)

    apps[id] = (active, frame.isEmpty ? apps[id]?.frame ?? .zero : frame)

    guard let window = panels[id]?.window else { return }

    if !active { return window.orderOut(nil) }

    if wanted.contains(id), !window.isVisible { window.orderFrontRegardless() }
  }

  /// The app's process ended, so its panel goes with it until the app opens again.
  func ended(_ folder: URL) {
    let id = AppBundle.id(of: folder)

    apps[id] = nil
    panels[id]?.window?.orderOut(nil)
  }

  /// The app's panel, if it was made.
  func open(for folder: URL) -> ProjectWindowController? { panels[AppBundle.id(of: folder.standardizedFileURL)] }
}

/// The card under a panel's title bar for capabilities the app's manifest added: the approval page's line for each, and one button
/// that grants them. The app runs with its old grants until then.
@MainActor
enum AppGrantCard {
  private static let identifier = NSUserInterfaceItemIdentifier("app-grant-card")

  /// Shows `lines` in the panel, or takes the card away when there are none.
  static func show(_ lines: [String], in panel: ProjectWindowController, allow: @escaping () -> Void) {
    guard let window = panel.window else { return }

    if let index = window.titlebarAccessoryViewControllers.firstIndex(where: { $0.view.identifier == identifier }) { window.removeTitlebarAccessoryViewController(at: index) }

    guard !lines.isEmpty else { return }

    let text = NSTextField(wrappingLabelWithString: lines.joined(separator: "\n"))
    let button = NSButton(title: String(localized: .appGrantAllow), target: nil, action: nil)
    let icon = NSImageView(image: NSImage(systemSymbolName: "lock.open", accessibilityDescription: nil) ?? NSImage())
    let row = NSStackView(views: [icon, text, button])
    let controller = Card()

    controller.allow = allow
    text.isSelectable = true
    text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    button.target = controller
    button.action = #selector(Card.allowPressed(_:))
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
    var allow: () -> Void = {}

    @objc func allowPressed(_ sender: Any?) { allow() }
  }
}

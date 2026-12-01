import AppKit

/// Which list a project window's sidebar shows.
enum SidebarKind: Int, CaseIterable {
  case sessions, files

  var symbol: String { self == .sessions ? "bubble.left.and.bubble.right" : "folder" }
  var title: String { String(localized: self == .sessions ? .sidebarSessions : .sidebarFiles) }
}

/// A project window's sidebar: a row of icon buttons that picks sessions or files, over the chosen list, over the filter bar. The
/// choice is remembered, so new windows start on the list last picked. Each list keeps its own filter text.
final class SidebarContainer: NSViewController {
  private static let kindKey = "SidebarKind"
  let sessions: SessionSidebar
  let files: FileSidebar
  private(set) var kind = SidebarKind(rawValue: UserDefaults.standard.integer(forKey: SidebarContainer.kindKey)) ?? .sessions
  var onKindChange: () -> Void = {}
  private var buttons: [SidebarKind: NSButton] = [:]
  private let filterBar = SidebarFilterBar(newTitle: String(localized: .conversationNew), action: #selector(ProjectWindowController.newConversation(_:)))
  private var keyObservers: [NSObjectProtocol] = []

  init(sessions: SessionSidebar, files: FileSidebar) {
    self.sessions = sessions
    self.files = files
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SidebarContainer is built in code") }

  isolated deinit {
    for observer in keyObservers { NotificationCenter.default.removeObserver(observer) }
  }

  override func loadView() {
    view = NSView()
    let dock = NSStackView()
    dock.spacing = 2
    dock.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(dock)

    for kind in SidebarKind.allCases {
      let button = NSButton(image: NSImage(), target: self, action: #selector(pick(_:)))
      button.tag = kind.rawValue
      button.bezelStyle = .accessoryBarAction
      button.showsBorderOnlyWhileMouseInside = true
      button.imagePosition = .imageOnly
      button.toolTip = kind.title
      button.setAccessibilityLabel(kind.title)
      button.widthAnchor.constraint(equalToConstant: 30).isActive = true
      button.heightAnchor.constraint(equalToConstant: 24).isActive = true
      buttons[kind] = button
      dock.addArrangedSubview(button)
    }

    filterBar.translatesAutoresizingMaskIntoConstraints = false
    filterBar.onQuery = { [unowned self] query in
      if kind == .files {
        files.query = query
      } else {
        sessions.query = query
      }
    }
    view.addSubview(filterBar)

    for child in [sessions, files] as [NSViewController] {
      addChild(child)
      child.view.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(child.view)
      NSLayoutConstraint.activate([
        child.view.topAnchor.constraint(equalTo: dock.bottomAnchor, constant: 6),
        child.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
        child.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        child.view.bottomAnchor.constraint(equalTo: filterBar.topAnchor)
      ])
    }

    NSLayoutConstraint.activate([
      dock.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
      dock.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      filterBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      filterBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      filterBar.bottomAnchor.constraint(equalTo: view.bottomAnchor)
    ])
    showKind()
  }

  override func viewWillAppear() {
    super.viewWillAppear()
    guard keyObservers.isEmpty, let window = view.window else { return }

    keyObservers = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification].map { name in
      NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.tintButtons() } }
    }
  }

  @objc private func pick(_ sender: NSButton) {
    guard let picked = SidebarKind(rawValue: sender.tag) else { return }

    show(picked)
  }

  /// Shows `kind`'s list and moves the keyboard to it.
  func show(_ kind: SidebarKind) {
    self.kind = kind
    UserDefaults.standard.set(kind.rawValue, forKey: Self.kindKey)
    showKind()
    view.window?.makeFirstResponder(kind == .files ? files.outline : (sessions.view as? NSScrollView)?.documentView)
    onKindChange()
  }

  private func showKind() {
    sessions.view.isHidden = kind != .sessions
    files.view.isHidden = kind != .files

    if kind == .files { files.activate() }

    filterBar.show(query: kind == .files ? files.query : sessions.query, sortMenu: kind == .sessions ? SidebarMenu.order.menu(.sidebar) : nil) { [unowned self] in filterState() }
    tintButtons()
  }

  /// The filter menu for the list on screen: sessions by message age, files to the modified ones. Both filters are read, so a caller
  /// inside `keepCurrent` follows either.
  func filterState() -> (menu: NSMenu, isOn: Bool) {
    let messageAge = SidebarSettings.shared.style.messageAge
    let modifiedOnly = FileFilter.shared.modifiedOnly
    guard kind == .files else { return (SidebarMenu.messageAge.menu(.sidebar), messageAge != nil) }

    let menu = NSMenu(title: String(localized: .sidebarFilterFiles))
    menu.addItem(withTitle: String(localized: .filesModifiedOnly), action: #selector(ProjectSplitController.toggleModifiedFiles(_:)), keyEquivalent: "")
    return (menu, modifiedOnly)
  }

  /// The chosen button is filled, and takes the accent color while the window is key.
  private func tintButtons() {
    let isKey = view.window?.isKeyWindow ?? true

    for (kind, button) in buttons {
      let chosen = kind == self.kind
      button.image = NSImage(systemSymbolName: chosen ? kind.symbol + ".fill" : kind.symbol, accessibilityDescription: kind.title)
      button.contentTintColor = chosen && isKey ? .controlAccentColor : .secondaryLabelColor
    }
  }
}

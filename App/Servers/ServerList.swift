import AppKit

/// One launch.json configuration as the servers popover shows it.
struct ServerListRow: Equatable, Identifiable {
  enum State { case stopped, starting, running, failed }

  var name: String
  var address: String
  var state: State
  /// When a running server started, for its uptime.
  var started: Date?
  /// How a failed server ended.
  var ending: String?
  /// Whether it has run, so the bottom panel has its log.
  var hasLog: Bool

  var id: String { name }
  var isRunning: Bool { state == .running || state == .starting }

  @MainActor
  static func rows(_ servers: WindowServers) -> [ServerListRow] {
    servers.offer.configurations.map { configuration in
      let server = servers.server(named: configuration.name)
      var state = State.stopped

      if let server, server.isRunning { state = server.isReady ? .running : .starting }

      if server?.failed == true { state = .failed }

      let address = server.flatMap { $0.isRunning ? $0.url.absoluteString : nil } ?? configuration.address

      return ServerListRow(name: configuration.name, address: address.replacing(/^[a-z]+:\/\//, with: ""), state: state, started: server?.isRunning == true ? server?.started : nil, ending: server?.failed == true ? server?.menuStatus(now: .now) : nil, hasLog: server != nil)
    }
  }
}

/// The toolbar's servers popover: every launch.json configuration with its address and how it is going, a button that opens its
/// log in the bottom panel and one that starts or stops it. Return or a double-click opens a running server's page.
final class ServerListController: ListController, NSMenuItemValidation {
  private unowned let servers: WindowServers
  private let onShowLog: (String) -> Void
  private var ticker: Task<Void, Never>?

  var rows: [ServerListRow] = [] {
    didSet {
      guard rows != oldValue else { return }

      reload(rows.map(\.id))
    }
  }

  private var menuRows: [ServerListRow] { rows.filter { menuIds.contains($0.id) } }

  init(servers: WindowServers, onShowLog: @escaping (String) -> Void) {
    self.servers = servers
    self.onShowLog = onShowLog
    super.init(rowHeight: 26, visibleRows: 12, label: String(localized: .toolbarServers), width: 560)
    tableView.onReturn = { [unowned self] in openPages(selectedIds) }
    tableView.target = self
    tableView.doubleAction = #selector(openClickedPage(_:))
  }

  override func loadView() {
    super.loadView()
    setMenu([
      (String(localized: .serverStart), #selector(toggleServers(_:))),
      (String(localized: .serverRestart), #selector(restartServers(_:))),
      (String(localized: .serverOpenPageCommand), #selector(openMenuPages(_:))),
      (String(localized: .serverCopyAddress), #selector(copyAddress(_:))),
      (String(localized: .serverShowLog), #selector(showLog(_:)))
    ])
    tableView.menu?.insertItem(.separator(), at: 4)
    tableView.menu?.insertItem(.separator(), at: 2)
  }

  /// Uptimes count up once a second while the popover is on screen.
  override func viewDidAppear() {
    super.viewDidAppear()
    ticker = everySecond(self) { list in
      for row in 0..<list.tableView.numberOfRows { (list.tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? ServerCellView)?.showStatus() }
    }
  }

  override func viewDidDisappear() {
    super.viewDidDisappear()
    ticker?.cancel()
    ticker = nil
  }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    let identifier = NSUserInterfaceItemIdentifier("server")
    let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? ServerCellView ?? ServerCellView()

    cell.identifier = identifier
    cell.row = rows[row]
    cell.onShowLog = { [unowned self] name in onShowLog(name) }
    cell.onToggle = { [unowned self] name in servers.toggle(name) }
    return cell
  }

  func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
    let view = ServerRowView()
    view.showsSeparator = row < rows.count - 1
    return view
  }

  func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? { rows[row].name }

  // MARK: Commands

  @objc private func toggleServers(_ sender: Any?) {
    let stop = menuRows.contains(where: \.isRunning)

    for row in menuRows where row.isRunning == stop { servers.toggle(row.name) }
  }

  @objc private func restartServers(_ sender: Any?) {
    for row in menuRows where row.isRunning {
      guard let server = servers.server(named: row.name) else { continue }

      Task { await servers.restart(server) }
    }
  }

  @objc private func openMenuPages(_ sender: Any?) { openPages(menuIds) }

  @objc private func openClickedPage(_ sender: Any?) {
    if tableView.clickedRow >= 0 { openPages([rows[tableView.clickedRow].id]) }
  }

  private func openPages(_ names: [String]) {
    for name in names {
      guard let server = servers.server(named: name), server.isRunning else { continue }

      servers.openPage(server)
    }
  }

  @objc private func copyAddress(_ sender: Any?) {
    guard let row = menuRows.first else { return }

    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(row.address, forType: .string)
  }

  @objc private func showLog(_ sender: Any?) {
    if let row = menuRows.first { onShowLog(row.name) }
  }

  /// Start reads Stop when any server the menu is for runs.
  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    let chosen = menuRows

    switch menuItem.action {
    case #selector(toggleServers(_:)):
      menuItem.title = String(localized: chosen.contains(where: \.isRunning) ? .serverStop : .serverStart)
      return !chosen.isEmpty
    case #selector(restartServers(_:)), #selector(openMenuPages(_:)): return chosen.contains(where: \.isRunning)
    case #selector(copyAddress(_:)): return chosen.count == 1
    case #selector(showLog(_:)): return chosen.count == 1 && chosen[0].hasLog
    default: return true
    }
  }
}

/// A server row with a separator under it, except under the last row.
final class ServerRowView: NSTableRowView {
  var showsSeparator = false

  override func drawBackground(in dirtyRect: NSRect) {
    super.drawBackground(in: dirtyRect)
    guard showsSeparator, !isSelected, !isNextRowSelected else { return }

    NSColor.separatorColor.setFill()
    NSRect(x: bounds.minX + 40, y: bounds.maxY - 1, width: bounds.width - 50, height: 1).fill()
  }
}

/// One server: its status mark and name, its address, its uptime or how it ended, then Show Log and Start or Stop.
final class ServerCellView: NSTableCellView {
  var row: ServerListRow? {
    didSet {
      if row != oldValue { show() }
    }
  }

  var onShowLog: (String) -> Void = { _ in }
  var onToggle: (String) -> Void = { _ in }

  private let mark = NSImageView()
  private let name = NSTextField(labelWithString: "")
  private let address = NSTextField(labelWithString: "")
  private let status = NSTextField(labelWithString: "")
  private let logButton = NSButton()
  private let runButton = NSButton()

  init() {
    super.init(frame: .zero)
    name.lineBreakMode = .byTruncatingMiddle
    name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    address.lineBreakMode = .byTruncatingTail
    status.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    status.lineBreakMode = .byTruncatingTail
    logButton.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: String(localized: .serverShowLog))
    logButton.toolTip = String(localized: .serverShowLog)
    logButton.action = #selector(showLog)

    for button in [logButton, runButton] {
      button.isBordered = false
      button.bezelStyle = .accessoryBarAction
      button.target = self
    }

    runButton.action = #selector(toggle)
    textField = name

    for view in [mark, name, address, status, logButton, runButton] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }

    NSLayoutConstraint.activate([
      mark.centerXAnchor.constraint(equalTo: leadingAnchor, constant: 14),
      mark.centerYAnchor.constraint(equalTo: centerYAnchor),
      name.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 30),
      name.centerYAnchor.constraint(equalTo: centerYAnchor),
      name.trailingAnchor.constraint(lessThanOrEqualTo: address.leadingAnchor, constant: -12),
      address.leadingAnchor.constraint(equalTo: trailingAnchor, constant: -300),
      address.widthAnchor.constraint(equalToConstant: 140),
      address.centerYAnchor.constraint(equalTo: centerYAnchor),
      status.leadingAnchor.constraint(equalTo: address.trailingAnchor, constant: 8),
      status.trailingAnchor.constraint(equalTo: logButton.leadingAnchor, constant: -8),
      status.centerYAnchor.constraint(equalTo: centerYAnchor),
      logButton.trailingAnchor.constraint(equalTo: runButton.leadingAnchor, constant: -6),
      logButton.centerYAnchor.constraint(equalTo: centerYAnchor),
      runButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
      runButton.centerYAnchor.constraint(equalTo: centerYAnchor),
      runButton.widthAnchor.constraint(equalToConstant: 22),
      logButton.widthAnchor.constraint(equalToConstant: 22)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ServerCellView is built in code") }

  private func show() {
    guard let row else { return }

    let marks: [ServerListRow.State: (symbol: String, label: String, color: NSColor)] = [
      .running: ("circle.fill", String(localized: .statusRunning), .systemGreen),
      .starting: ("circle.dotted", String(localized: .serverStarting), .systemOrange),
      .failed: ("exclamationmark.triangle.fill", String(localized: .serverFailed), .systemRed),
      .stopped: ("circle", String(localized: .serverStopped), .tertiaryLabelColor)
    ]
    let state = marks[row.state]!
    let small = NSImage.SymbolConfiguration(scale: row.state == .failed ? .medium : .small)

    mark.image = NSImage(systemSymbolName: state.symbol, accessibilityDescription: state.label)?.withSymbolConfiguration(small)
    mark.contentTintColor = state.color
    name.stringValue = row.name
    address.stringValue = row.address
    address.textColor = row.state == .running ? .labelColor : .secondaryLabelColor
    status.textColor = row.state == .failed ? .systemRed : .secondaryLabelColor
    logButton.isEnabled = row.hasLog
    runButton.image = NSImage(systemSymbolName: row.isRunning ? "stop.fill" : "play.fill", accessibilityDescription: String(localized: row.isRunning ? .serverStop : .serverStart))
    runButton.toolTip = String(localized: row.isRunning ? .serverStop : .serverStart)
    showStatus()
  }

  /// A running server's uptime, "Starting…" until its address answers, or how a failed one ended.
  func showStatus() {
    guard let row else { return }

    switch row.state {
    case .running: status.stringValue = row.started.map { uptimeText(since: $0, now: .now) } ?? ""
    case .starting: status.stringValue = String(localized: .serverStarting)
    case .failed: status.stringValue = row.ending ?? ""
    case .stopped: status.stringValue = ""
    }
  }

  @objc private func showLog() {
    if let row { onShowLog(row.name) }
  }

  @objc private func toggle() {
    if let row { onToggle(row.name) }
  }
}

/// A toolbar image of how many servers run: a green dot and the count, a hollow gray dot alone when none run, or a red warning in
/// place of the dot while a failure is unseen. Drawn when shown, so its colors follow the appearance.
@MainActor
func serverCountImage(_ activity: ServerActivity, label: String) -> NSImage {
  let count = (activity.runningCount > 0 ? "\(activity.runningCount)" : "") as NSString
  let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
  let textSize = count.size(withAttributes: [.font: font])
  let markWidth = activity.needsAttention ? 15.0 : 8.0
  let size = NSSize(width: ceil(markWidth + (count.length > 0 ? 4 + textSize.width : 0)), height: 18)

  let image = NSImage(size: size, flipped: false) { rect in
    let mark = NSRect(x: 0, y: (rect.height - markWidth) / 2, width: markWidth, height: markWidth)

    if activity.needsAttention {
      let warning = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)?.withSymbolConfiguration(.init(paletteColors: [.systemRed]))
      warning?.draw(in: mark)
    } else if activity.runningCount > 0 {
      NSColor.systemGreen.setFill()
      NSBezierPath(ovalIn: mark).fill()
    } else {
      let ring = NSBezierPath(ovalIn: mark.insetBy(dx: 0.75, dy: 0.75))
      ring.lineWidth = 1.5
      NSColor.tertiaryLabelColor.setStroke()
      ring.stroke()
    }

    count.draw(at: NSPoint(x: markWidth + 4, y: (rect.height - textSize.height) / 2), withAttributes: [.font: font, .foregroundColor: NSColor.labelColor])
    return true
  }

  image.accessibilityDescription = label
  return image
}

import AppKit
import TheseusCore

/// The sidebar's servers list: the servers popover's rows and controls, a line saying there are none, or a button that says why
/// launch.json can't be read.
final class ServerSidebar: NSViewController {
  private unowned let servers: WindowServers
  let list: ServerListController
  private let empty = NSTextField(labelWithString: String(localized: .serverNone))
  private let problem = NSButton(title: String(localized: .serverProblemMenu), target: nil, action: nil)

  init(servers: WindowServers) {
    self.servers = servers
    list = ServerListController(servers: servers, inPopover: false) { [weak servers] name in servers?.panel?.showLog(name) }
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ServerSidebar is built in code") }

  override func loadView() {
    let root = NSView()
    empty.textColor = .secondaryLabelColor
    empty.alignment = .center
    problem.target = servers
    problem.action = #selector(WindowServers.showLaunchFileProblem(_:))
    problem.bezelStyle = .push
    addChild(list)

    for view in [list.view, empty, problem] {
      view.translatesAutoresizingMaskIntoConstraints = false
      root.addSubview(view)
    }

    NSLayoutConstraint.activate([
      list.view.topAnchor.constraint(equalTo: root.topAnchor),
      list.view.bottomAnchor.constraint(equalTo: root.bottomAnchor),
      list.view.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      list.view.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      empty.centerYAnchor.constraint(equalTo: root.centerYAnchor),
      empty.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
      empty.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
      problem.centerYAnchor.constraint(equalTo: root.centerYAnchor),
      problem.centerXAnchor.constraint(equalTo: root.centerXAnchor)
    ])
    view = root
    keepCurrent(self) { $0.refresh() }
  }

  /// Showing the list shows every failure by its server, as opening the popover does.
  func seeFailures() { servers.seeFailures() }

  private func refresh() {
    let broken = servers.offer.problem != nil
    list.rows = broken ? [] : ServerListRow.rows(servers)
    problem.isHidden = !broken
    empty.isHidden = broken || !list.rows.isEmpty
  }
}

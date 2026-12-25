import AppKit

/// The Coach pane's tables and Skills report under its filter bar. Each fills the space under the bar, and the pane shows one at a time.
final class CoachLists: NSViewController {
  private let bar: PaneFilterBar
  private let tables: [NSViewController]

  init(bar: PaneFilterBar, tables: [NSViewController]) {
    self.bar = bar
    self.tables = tables
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("CoachLists is built in code") }

  override func loadView() {
    let container = NSView()
    addChild(bar)
    bar.view.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(bar.view)
    // The bar sits under the toolbar, and the tables under the bar.
    NSLayoutConstraint.activate([
      bar.view.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor),
      bar.view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      bar.view.trailingAnchor.constraint(equalTo: container.trailingAnchor)
    ])

    for table in tables {
      addChild(table)
      table.view.translatesAutoresizingMaskIntoConstraints = false
      container.addSubview(table.view)
      NSLayoutConstraint.activate([
        table.view.topAnchor.constraint(equalTo: bar.view.bottomAnchor),
        table.view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        table.view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        table.view.trailingAnchor.constraint(equalTo: container.trailingAnchor)
      ])
    }

    view = container
  }
}

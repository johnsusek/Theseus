import AppKit
import ClaudeWorkspace
import TheseusCore

/// Conversation > Show All History's page: every session of every project by day, with a search field. Esc or the menu hides it.
final class HistoryPage: NSStackView {
  let history = HistoryView()

  init() {
    super.init(frame: .zero)

    let search = NSSearchField()
    search.placeholderString = String(localized: .historySearch)
    search.target = self
    search.action = #selector(searchHistory(_:))
    search.widthAnchor.constraint(equalToConstant: 200).isActive = true

    let searchRow = NSStackView()
    searchRow.setViews([search], in: .trailing)

    orientation = .vertical
    alignment = .centerX
    spacing = 10
    edgeInsets = NSEdgeInsets(top: 12, left: 0, bottom: 0, right: 0)
    setViews([searchRow, history], in: .top)

    NSLayoutConstraint.activate([
      searchRow.widthAnchor.constraint(equalTo: widthAnchor, constant: -48),
      history.widthAnchor.constraint(equalTo: widthAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("HistoryPage is built in code") }

  @objc private func searchHistory(_ sender: NSSearchField) {
    history.search = sender.stringValue
  }
}

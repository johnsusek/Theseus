import AppKit
import ClaudeWorkspace
import TheseusCore

/// History > Show All History's page: every session of every project by day, with a search field.
final class HistoryPage: NSStackView {
  let history = HistoryView()

  init() {
    super.init(frame: .zero)

    let search = NSSearchField()
    search.placeholderString = String(localized: .historySearch)
    search.target = self
    search.action = #selector(searchHistory(_:))
    search.widthAnchor.constraint(equalToConstant: 200).isActive = true

    let hide = NSButton(title: String(localized: .conversationMenuHideHistory), target: nil, action: #selector(ConversationController.toggleHistory(_:)))
    hide.isBordered = false
    hide.contentTintColor = .linkColor
    hide.font = .systemFont(ofSize: 13)

    let heading = NSTextField(labelWithString: String(localized: .historyTitle))
    heading.font = .systemFont(ofSize: 22, weight: .bold)
    let trailing = NSStackView(views: [search, hide])
    trailing.spacing = 16
    let headingRow = NSStackView()
    headingRow.alignment = .centerY
    headingRow.setViews([heading], in: .leading)
    headingRow.setViews([trailing], in: .trailing)

    orientation = .vertical
    alignment = .centerX
    spacing = 10
    edgeInsets = NSEdgeInsets(top: 24, left: 0, bottom: 0, right: 0)
    setViews([headingRow, history], in: .top)

    NSLayoutConstraint.activate([
      headingRow.widthAnchor.constraint(equalTo: widthAnchor, constant: -48),
      history.widthAnchor.constraint(equalTo: widthAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("HistoryPage is built in code") }

  @objc private func searchHistory(_ sender: NSSearchField) {
    history.search = sender.stringValue
  }
}

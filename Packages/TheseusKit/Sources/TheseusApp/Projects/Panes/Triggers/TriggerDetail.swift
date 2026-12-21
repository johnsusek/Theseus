import AppKit
import ClaudeWorkspace

/// Under the Triggers table: the conversation the selected trigger started last, read only and following it as it works, or a line
/// saying why there is none.
final class TriggerDetail: NSViewController {
  private let preview: ConversationPreview
  private let note = NSTextField(labelWithString: "")

  init(services: AppServices) {
    preview = ConversationPreview(services: services)
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("TriggerDetail is built in code") }

  override func loadView() {
    let root = NSView()
    addChild(preview)
    note.font = .preferredFont(forTextStyle: .title3)
    note.textColor = .secondaryLabelColor
    note.alignment = .center

    for view in [preview.view, note] {
      view.translatesAutoresizingMaskIntoConstraints = false
      root.addSubview(view)
    }

    NSLayoutConstraint.activate([
      preview.view.topAnchor.constraint(equalTo: root.topAnchor),
      preview.view.bottomAnchor.constraint(equalTo: root.bottomAnchor),
      preview.view.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      preview.view.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      note.centerYAnchor.constraint(equalTo: root.centerYAnchor),
      note.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
      note.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16)
    ])
    view = root
  }

  /// Shows `session`, else `empty` in its place. Nil lets the last conversation's history go.
  func show(_ session: Session?, empty: String) {
    loadViewIfNeeded()
    preview.show(session.map { [$0] } ?? [], rows: session == nil ? 0 : 1)
    preview.view.isHidden = session == nil
    note.stringValue = empty
    note.isHidden = session != nil
  }
}

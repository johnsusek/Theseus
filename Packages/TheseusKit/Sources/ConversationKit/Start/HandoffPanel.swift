import AppKit
import TheseusCore

/// A group box for one handoff: its file, which opens in the Viewer, when it last changed, and a button that starts each open task, or
/// Continue Work when it lists none.
final class HandoffPanel: NSBox {
  private let handoff: Handoff
  private let open: (URL) -> Void
  private let send: (String) -> Void
  /// The prompt each task button sends, by its tag.
  private var prompts: [String] = []

  init(handoff: Handoff, open: @escaping (URL) -> Void, send: @escaping (String) -> Void) {
    self.handoff = handoff
    self.open = open
    self.send = send
    super.init(frame: .zero)
    boxType = .primary
    titlePosition = .noTitle
    contentViewMargins = NSSize(width: 12, height: 10)
    translatesAutoresizingMaskIntoConstraints = false
    setAccessibilityLabel(String(localized: .startHandoff))

    let file = NSButton(title: handoff.file.lastPathComponent, target: self, action: #selector(openFile))
    file.image = NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)
    file.isBordered = false
    file.imagePosition = .imageLeading
    file.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
    file.setContentHuggingPriority(.required, for: .horizontal)
    file.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let date = NSTextField(labelWithString: handoff.modified?.formatted(.relative(presentation: .named)) ?? "")
    date.textColor = .secondaryLabelColor
    date.setContentCompressionResistancePriority(.required, for: .horizontal)

    let header = NSStackView(views: [file, NSView(), date])
    header.orientation = .horizontal
    header.distribution = .fill

    let path = handoff.file.path
    let tasks = handoff.tasks.prefix(Handoff.shownTasks)
    let buttons = tasks.isEmpty ? [taskButton(String(localized: .startContinueWork), detail: nil, prompt: String(localized: .startPromptContinue(path: path)))] : tasks.map { taskButton($0.title, detail: $0.text, prompt: String(localized: .startPromptTask(path: path, task: $0.text))) }

    let column = NSStackView(views: [header] + buttons)
    column.orientation = .vertical
    column.alignment = .leading
    column.spacing = 4
    column.setCustomSpacing(8, after: header)
    column.translatesAutoresizingMaskIntoConstraints = false
    let content = NSView()
    contentView = content
    content.addSubview(column)

    NSLayoutConstraint.activate([
      column.topAnchor.constraint(equalTo: content.topAnchor),
      column.bottomAnchor.constraint(equalTo: content.bottomAnchor),
      column.leadingAnchor.constraint(equalTo: content.leadingAnchor),
      column.trailingAnchor.constraint(equalTo: content.trailingAnchor),
      header.widthAnchor.constraint(equalTo: column.widthAnchor)
    ] + buttons.map { $0.widthAnchor.constraint(equalTo: column.widthAnchor) })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("HandoffPanel is built in code") }

  /// A full-width button with the task's title on one line; its tooltip and accessibility label hold the whole task.
  private func taskButton(_ title: String, detail: String?, prompt: String) -> NSButton {
    let button = NSButton(title: title, target: self, action: #selector(sendTask(_:)))
    button.image = NSImage(systemSymbolName: "arrow.right.circle", accessibilityDescription: nil)
    button.bezelStyle = .accessoryBarAction
    button.controlSize = .large
    button.imagePosition = .imageLeading
    button.alignment = .left
    button.lineBreakMode = .byTruncatingTail
    button.usesSingleLineMode = true
    button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    button.tag = prompts.count
    prompts.append(prompt)

    if let detail {
      button.toolTip = detail
      button.setAccessibilityLabel(detail)
    }

    return button
  }

  @objc private func openFile() { open(handoff.file) }

  @objc private func sendTask(_ sender: NSButton) { send(prompts[sender.tag]) }
}

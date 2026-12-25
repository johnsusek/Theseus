import AppKit
import TheseusCore

/// A bookmarked command on the start screen: its title, its description cut to one line and Send across the first line, then a field per
/// argument, equal in width. Send, or Return in a field, sends the command with what the fields hold.
final class CommandRow: NSView {
  /// The argument fields in order, which the start screen chains for Tab.
  let fields: [NSTextField]
  let skill: Skill
  private let send: (String) -> Void
  private let remove: () -> Void

  init(_ command: BookmarkedCommand, send: @escaping (String) -> Void, remove: @escaping () -> Void) {
    skill = command.skill
    self.send = send
    self.remove = remove
    fields = command.skill.arguments.map { name in
      let field = NSTextField(string: "")
      field.placeholderString = name
      field.setAccessibilityLabel(String(localized: .commandsFieldLabel(command: command.skill.title, argument: name)))
      field.cell?.sendsActionOnEndEditing = false
      field.lineBreakMode = .byTruncatingTail
      field.usesSingleLineMode = true
      field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      return field
    }
    super.init(frame: .zero)

    let title = NSTextField(labelWithString: skill.title)
    title.textColor = .labelColor
    title.lineBreakMode = .byTruncatingTail
    title.setContentHuggingPriority(.defaultHigh, for: .horizontal)
    title.setContentCompressionResistancePriority(.defaultHigh - 1, for: .horizontal)

    // Line breaks read as spaces, as in the Skills list.
    let description = NSTextField(labelWithString: skill.description.split(whereSeparator: \.isNewline).joined(separator: " "))
    description.textColor = .secondaryLabelColor
    description.lineBreakMode = .byTruncatingTail
    description.maximumNumberOfLines = 1
    description.usesSingleLineMode = true
    description.toolTip = skill.description.isEmpty ? nil : skill.description
    description.isHidden = skill.description.isEmpty
    description.setContentHuggingPriority(.defaultLow, for: .horizontal)
    description.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let button = NSButton(title: String(localized: .commandsSend), target: self, action: #selector(sendCommand(_:)))
    button.bezelStyle = .accessoryBarAction
    button.setAccessibilityLabel(String(localized: .commandsSendLabel(command: skill.title)))
    button.setContentHuggingPriority(.required, for: .horizontal)
    button.setContentCompressionResistancePriority(.required, for: .horizontal)

    // Takes the line's slack when there is no description, so Send stays at the trailing edge.
    let filler = NSView()
    filler.isHidden = !skill.description.isEmpty
    filler.setContentHuggingPriority(.init(1), for: .horizontal)

    let first = NSStackView(views: [title, description, filler, button])
    first.orientation = .horizontal
    first.distribution = .fill
    first.spacing = 6
    let column = NSStackView(views: [first])
    column.orientation = .vertical
    column.alignment = .leading
    column.spacing = 6
    column.translatesAutoresizingMaskIntoConstraints = false
    addSubview(column)

    NSLayoutConstraint.activate([
      column.topAnchor.constraint(equalTo: topAnchor),
      column.bottomAnchor.constraint(equalTo: bottomAnchor),
      column.leadingAnchor.constraint(equalTo: leadingAnchor),
      column.trailingAnchor.constraint(equalTo: trailingAnchor),
      first.widthAnchor.constraint(equalTo: column.widthAnchor)
    ])

    if !fields.isEmpty {
      for field in fields {
        field.target = self
        field.action = #selector(sendCommand(_:))
      }

      let second = NSStackView(views: fields)
      second.orientation = .horizontal
      second.distribution = .fillEqually
      second.spacing = 6
      column.addArrangedSubview(second)
      second.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
    }

    let menu = NSMenu()
    menu.addItem(NSMenuItem(title: String(localized: .commandsRemoveBookmark), action: #selector(removeBookmark(_:)), keyEquivalent: ""))
    menu.items.first?.target = self
    self.menu = menu
    button.menu = menu
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("CommandRow is built in code") }

  @objc private func sendCommand(_ sender: Any?) { send(skill.message(fields.map(\.stringValue))) }

  @objc private func removeBookmark(_ sender: Any?) { remove() }
}

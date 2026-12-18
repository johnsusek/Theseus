import AppKit
import ClaudeWorkspace

/// A skill's row: its name over one line of description, and a mark when only the user or only Claude can use it.
final class SkillCell: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("SkillCell")
  private let name = NSTextField(labelWithString: "")
  private let summary = NSTextField(labelWithString: "")
  private let mark = NSImageView()

  init() {
    super.init(frame: .zero)
    identifier = Self.identifier
    summary.textColor = .secondaryLabelColor
    mark.contentTintColor = .secondaryLabelColor
    mark.symbolConfiguration = NSImage.SymbolConfiguration(scale: .small)
    mark.setContentHuggingPriority(.required, for: .horizontal)
    mark.setContentCompressionResistancePriority(.required, for: .horizontal)

    for label in [name, summary] {
      label.lineBreakMode = .byTruncatingTail
      label.maximumNumberOfLines = 1
      label.cell?.usesSingleLineMode = true
      label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    let text = NSStackView(views: [name, summary])
    text.orientation = .vertical
    text.alignment = .leading
    text.spacing = 1
    let spacer = NSView()
    spacer.setContentHuggingPriority(.init(1), for: .horizontal)
    let row = NSStackView(views: [text, spacer, mark])
    row.alignment = .centerY
    row.spacing = 6
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
      row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
      row.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SkillCell is built in code") }

  func show(_ skill: Skill) {
    name.stringValue = skill.title
    summary.stringValue = skill.description.split(whereSeparator: \.isNewline).joined(separator: " ")
    summary.isHidden = skill.description.isEmpty
    toolTip = skill.description.isEmpty ? nil : skill.description
    var symbol: String?
    var label: String?

    if skill.userInvocable && !skill.modelInvocable {
      symbol = "person"
      label = String(localized: .skillsOnlyYou)
    } else if skill.modelInvocable && !skill.userInvocable {
      symbol = "sparkles"
      label = String(localized: .skillsOnlyClaude)
    }

    mark.isHidden = symbol == nil
    mark.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: label) }
    mark.toolTip = label
  }
}

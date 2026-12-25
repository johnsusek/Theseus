import AppKit
import TheseusCore
import TheseusUI

/// Under the Coach pane's table: the selected row's mark and title, its buttons, and under them the advice with what the report
/// offers to copy, or what the report made of the conversation, read only.
final class CoachDetail: NSViewController {
  /// How a block of the text under the header is set.
  private enum Block {
    case prose, quiet, bullet, code
  }

  private let mark = NSImageView()
  private let titleLabel = NSTextField(labelWithString: "")
  private let summary = NSTextField(labelWithString: "")
  private let copyButton = NSButton(title: String(localized: .projectsCoachCopy), target: nil, action: nil)
  private let actButton = NSButton(title: "", target: nil, action: nil)
  private let none = NSTextField(labelWithString: String(localized: .projectsCoachNoneSelected))
  private let content = NSStackView()
  private let textScroll = NSTextView.scrollableTextView()
  private var textView: NSTextView? { textScroll.documentView as? NSTextView }
  private(set) var row: CoachRow?
  /// Whether Open Conversation can open a conversation: the workspace still lists it.
  var canOpen: (CoachSession) -> Bool = { _ in false }
  /// Try in New Conversation for advice, Open Conversation for a conversation.
  var onAct: (CoachRow) -> Void = { _ in }
  var onCopy: (CoachAdvice) -> Void = { _ in }

  override func loadView() {
    mark.symbolConfiguration = .init(textStyle: .title2)
    mark.setContentHuggingPriority(.required, for: .horizontal)
    titleLabel.font = .preferredFont(forTextStyle: .headline)
    titleLabel.isSelectable = true
    titleLabel.lineBreakMode = .byTruncatingTail
    summary.textColor = .secondaryLabelColor
    summary.isSelectable = true
    summary.lineBreakMode = .byTruncatingTail

    for label in [titleLabel, summary] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }

    copyButton.target = self
    copyButton.action = #selector(copyClicked(_:))
    actButton.target = self
    actButton.action = #selector(actClicked(_:))
    actButton.tintProminence = .primary

    let labels = NSStackView(views: [titleLabel, summary])
    labels.orientation = .vertical
    labels.alignment = .leading
    labels.spacing = 4
    labels.setHuggingPriority(.defaultLow, for: .horizontal)

    let header = NSStackView(views: [mark, labels, copyButton, actButton])
    header.orientation = .horizontal
    header.alignment = .centerY
    header.spacing = 12
    header.setCustomSpacing(24, after: labels)
    header.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)

    let separator = NSBox()
    separator.boxType = .separator

    if let textView {
      textView.isEditable = false
      textView.isSelectable = true
      textView.textContainerInset = NSSize(width: 16, height: 16)
    }

    content.orientation = .vertical
    content.alignment = .leading
    content.distribution = .fill
    content.spacing = 0
    content.translatesAutoresizingMaskIntoConstraints = false

    for view in [header, separator, textScroll] as [NSView] {
      content.addArrangedSubview(view)
      view.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
    }

    // The text takes the height the header leaves.
    header.setContentHuggingPriority(.defaultHigh, for: .vertical)
    textScroll.setContentHuggingPriority(.defaultLow, for: .vertical)
    none.font = .preferredFont(forTextStyle: .title3)
    none.textColor = .secondaryLabelColor
    none.translatesAutoresizingMaskIntoConstraints = false

    // A box draws the text background behind the header too, so the pane reads as one page under the table.
    let root = NSBox()
    root.boxType = .custom
    root.borderWidth = 0
    root.fillColor = .textBackgroundColor
    root.contentViewMargins = .zero
    root.titlePosition = .noTitle

    let inside = NSView()
    inside.addSubview(content)
    inside.addSubview(none)
    root.contentView = inside
    NSLayoutConstraint.activate([
      content.topAnchor.constraint(equalTo: inside.topAnchor),
      content.bottomAnchor.constraint(equalTo: inside.bottomAnchor),
      content.leadingAnchor.constraint(equalTo: inside.leadingAnchor),
      content.trailingAnchor.constraint(equalTo: inside.trailingAnchor),
      none.centerXAnchor.constraint(equalTo: inside.centerXAnchor),
      none.centerYAnchor.constraint(equalTo: inside.centerYAnchor)
    ])
    view = root
    show(nil)
  }

  /// Shows `row`, or that none is selected.
  func show(_ row: CoachRow?) {
    loadViewIfNeeded()
    self.row = row
    none.isHidden = row != nil
    content.isHidden = row == nil
    guard let row else { return }

    let shown = row.mark
    mark.image = NSImage(systemSymbolName: shown.symbol, accessibilityDescription: shown.label)
    mark.contentTintColor = shown.tint
    titleLabel.stringValue = row.title

    let line = row.advice?.summary ?? row.session?.judgment?.goal ?? ""
    summary.stringValue = line
    summary.toolTip = line
    summary.isHidden = line.isEmpty
    copyButton.isHidden = row.advice?.snippet == nil

    switch row {
    case .advice(let advice):
      actButton.title = String(localized: .projectsCoachTry)
      actButton.isHidden = advice.prompt == nil
      actButton.isEnabled = true
    case .session(let session, _):
      actButton.title = String(localized: .projectsCoachOpenConversation)
      actButton.isHidden = false
      actButton.isEnabled = canOpen(session)
    }

    textView?.textStorage?.setAttributedString(text(blocks(row)))
    textView?.scrollToBeginningOfDocument(nil)
  }

  /// Advice reads as its body, a friction's examples as a list, then what there is to copy. A conversation reads as the report's
  /// summary and what went wrong, its counts, then the prompt it started with.
  private func blocks(_ row: CoachRow) -> [(Block, String)] {
    switch row {
    case .advice(let advice):
      return [(.prose, advice.body)] + advice.examples.map { (.bullet, $0) } + [(.code, advice.snippet ?? "")]
    case .session(let session, _):
      return [(.prose, session.judgment?.summary ?? ""), (.prose, session.judgment?.frictionDetail ?? ""), (.quiet, session.countsText), (.code, session.firstPrompt)]
    }
  }

  /// The blocks that hold text, one after another, each in its own type.
  private func text(_ blocks: [(Block, String)]) -> NSAttributedString {
    let bullet = NSTextList(markerFormat: .disc, options: 0).marker(forItemNumber: 1)
    let spaced = NSMutableParagraphStyle()
    spaced.paragraphSpacing = 10

    // The marker hangs in the indent the item's lines share.
    let item = NSMutableParagraphStyle()
    item.paragraphSpacing = 6
    item.firstLineHeadIndent = 8
    item.tabStops = [NSTextTab(textAlignment: .left, location: 22)]
    item.headIndent = 22

    let body = NSFont.preferredFont(forTextStyle: .body)
    let code = NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    let result = NSMutableAttributedString()

    for (block, string) in blocks where !string.isEmpty {
      if result.length > 0 { result.append(NSAttributedString(string: "\n")) }

      switch block {
      case .prose: result.append(NSAttributedString(string: string, attributes: [.font: body, .foregroundColor: NSColor.labelColor, .paragraphStyle: spaced]))
      case .quiet: result.append(NSAttributedString(string: string, attributes: [.font: body, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: spaced]))
      case .bullet: result.append(NSAttributedString(string: "\(bullet)\t\(string)", attributes: [.font: body, .foregroundColor: NSColor.labelColor, .paragraphStyle: item]))
      case .code: result.append(NSAttributedString(string: string, attributes: [.font: code, .foregroundColor: NSColor.labelColor]))
      }
    }

    return result
  }

  @objc private func copyClicked(_ sender: Any?) {
    guard let advice = row?.advice else { return }

    onCopy(advice)
  }

  @objc private func actClicked(_ sender: Any?) {
    guard let row else { return }

    onAct(row)
  }
}

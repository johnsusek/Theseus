import AppKit
import TheseusCore
import TheseusUI

/// Under the Doctor pane's table: the selected problem's mark, title and explanation, its Show In and Fix buttons, and the file or
/// output behind it, read only.
final class DoctorDetail: NSViewController {
  private let mark = NSImageView()
  private let titleLabel = NSTextField(labelWithString: "")
  private let explanation = NSTextField(labelWithString: "")
  private let showButton = NSButton(title: "", target: nil, action: nil)
  private let fixButton = NSButton(title: String(localized: .projectsDoctorFix), target: nil, action: nil)
  private let none = NSTextField(labelWithString: String(localized: .projectsDoctorNoneSelected))
  private let content = NSStackView()
  private let separator = NSBox()
  private let textScroll = NSTextView.scrollableTextView()
  private var textView: NSTextView? { textScroll.documentView as? NSTextView }
  private(set) var problem: DoctorProblem?
  /// Show In picked the problem's section.
  var onShow: (DoctorProblem) -> Void = { _ in }
  var onFix: (DoctorProblem) -> Void = { _ in }

  override func loadView() {
    mark.symbolConfiguration = .init(textStyle: .title2)
    mark.setContentHuggingPriority(.required, for: .horizontal)
    titleLabel.font = .preferredFont(forTextStyle: .headline)
    titleLabel.isSelectable = true
    titleLabel.lineBreakMode = .byTruncatingTail
    explanation.textColor = .secondaryLabelColor
    explanation.isSelectable = true
    explanation.lineBreakMode = .byTruncatingTail

    for label in [titleLabel, explanation] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }

    showButton.target = self
    showButton.action = #selector(showClicked(_:))
    fixButton.target = self
    fixButton.action = #selector(fixClicked(_:))
    fixButton.tintProminence = .primary

    let labels = NSStackView(views: [titleLabel, explanation])
    labels.orientation = .vertical
    labels.alignment = .leading
    labels.spacing = 4
    labels.setHuggingPriority(.defaultLow, for: .horizontal)

    let header = NSStackView(views: [mark, labels, showButton, fixButton])
    header.orientation = .horizontal
    header.alignment = .centerY
    header.spacing = 12
    header.setCustomSpacing(24, after: labels)
    header.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)

    separator.boxType = .separator

    if let textView {
      textView.isEditable = false
      textView.isSelectable = true
      textView.isRichText = false
      textView.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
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

    // The text takes the height the header leaves, and stays when empty, so the header keeps to the top.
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

  /// Shows `problem`, or that none is selected.
  func show(_ problem: DoctorProblem?) {
    loadViewIfNeeded()
    self.problem = problem
    none.isHidden = problem != nil
    content.isHidden = problem == nil
    guard let problem else { return }

    mark.image = NSImage(systemSymbolName: problem.mark.symbol, accessibilityDescription: problem.mark.label)
    mark.contentTintColor = problem.mark.tint
    titleLabel.stringValue = problem.title
    explanation.stringValue = problem.explanation
    explanation.toolTip = problem.explanation
    showButton.isHidden = problem.section == nil
    showButton.title = problem.section.map { String(localized: .projectsDoctorShowIn(list: $0.title)) } ?? ""

    let detail = problem.detail
    separator.isHidden = detail.isEmpty
    textView?.string = detail
    textView?.scrollToBeginningOfDocument(nil)
  }

  @objc private func showClicked(_ sender: Any?) {
    guard let problem else { return }

    onShow(problem)
  }

  @objc private func fixClicked(_ sender: Any?) {
    guard let problem else { return }

    onFix(problem)
  }
}

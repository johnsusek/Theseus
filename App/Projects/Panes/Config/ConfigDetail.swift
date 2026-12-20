import AppKit
import TheseusRenderer
import TheseusUI

/// Under a config pane's table: the selected item's file or text, read-only, or a line saying none is selected.
final class ConfigDetail: NSViewController {
  private let file = ViewerFileView()
  private let text = NSTextView.scrollableTextView()
  private let placeholder = ViewerPlaceholder()
  private var shown: NSView?

  override func loadView() {
    view = NSView()
    file.isEditable = false

    if let textView = text.documentView as? NSTextView {
      textView.isEditable = false
      textView.isRichText = false
      textView.font = TranscriptStyle.code
      textView.textContainerInset = NSSize(width: 12, height: 12)
    }

    show(nil)
  }

  /// A row with neither file nor text, such as a plugin with no README or manifest, shows nothing.
  func show(_ row: ConfigRow?) {
    guard let row else {
      placeholder.show(symbol: nil, title: String(localized: .projectsConfigNoFile))
      return display(placeholder)
    }

    if let shownText = row.text {
      (text.documentView as? NSTextView)?.string = shownText
      return display(text)
    }

    guard let url = row.file else {
      placeholder.show(symbol: nil, title: "")
      return display(placeholder)
    }

    file.show(url)
    display(file)
  }

  private func display(_ next: NSView) {
    guard shown !== next else { return }

    shown?.removeFromSuperview()
    shown = next
    next.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(next)
    NSLayoutConstraint.activate([
      next.topAnchor.constraint(equalTo: view.topAnchor),
      next.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      next.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      next.trailingAnchor.constraint(equalTo: view.trailingAnchor)
    ])
  }
}

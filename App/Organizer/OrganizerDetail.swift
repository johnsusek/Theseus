import AppKit
import ClaudeWorkspace
import SwiftUI
import TheseusUI

/// The selected row: its file, read-only, or its form. Several rows or none show a watermark.
final class OrganizerDetail: NSViewController {
  private let file = ViewerFileView()
  private let placeholder = ViewerPlaceholder()
  private var shown: NSView?
  /// The shown form's content, so a reload that leaves it unchanged keeps the form.
  private var shownForm: OrganizerForm.Content?

  override func loadView() {
    view = NSView()
    file.isEditable = false
  }

  func show(_ rows: [OrganizerRow]) {
    guard rows.count == 1, let row = rows.first else { return showPlaceholder(String(localized: .organizerNoSelection)) }

    if let form = row.form {
      guard form != shownForm else { return }

      display(NSHostingView(rootView: OrganizerForm(content: form)))
      shownForm = form
      return
    }

    // A plugin with neither a README nor a plugin.json has no file to show.
    guard let url = row.file else { return showPlaceholder("") }

    file.show(url)
    display(file)
  }

  func showPlaceholder(_ title: String) {
    placeholder.show(symbol: nil, title: title)
    display(placeholder)
  }

  private func display(_ next: NSView) {
    shownForm = nil
    guard shown !== next else { return }

    shown?.removeFromSuperview()
    shown = next
    next.frame = view.bounds
    next.autoresizingMask = [.width, .height]
    view.addSubview(next)
  }
}
